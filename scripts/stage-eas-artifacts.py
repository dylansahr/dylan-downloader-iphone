#!/usr/bin/env python3
"""Check prepared native inputs and stage only a complete current build."""
import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import shutil
import sys
import tempfile
import zipfile


ROOT = Path(__file__).resolve().parent.parent
NATIVE = ROOT / "ios"
EXCLUDED = {".git", ".github", ".build", "build", "dist", "node_modules",
            "__pycache__", ".cache", ".swiftpm", ".DS_Store"}


def digest(path):
    hasher = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            hasher.update(block)
    return hasher.hexdigest()


def regular_file(path):
    if path.is_symlink() or not path.is_file():
        raise ValueError("Missing or symbolic file: " + str(path))
    return path


def check_native_copy():
    manifest = json.loads(regular_file(ROOT / "native-copy-manifest.json").read_text())
    if manifest.get("schemaVersion") != 1 or set(manifest.get("excludedNames", [])) != EXCLUDED:
        raise ValueError("Invalid native copy manifest.")
    if NATIVE.is_symlink() or not NATIVE.is_dir():
        raise ValueError("The native project directory is missing or symbolic.")
    current = {}
    for directory, dirnames, filenames in os.walk(NATIVE):
        directory = Path(directory)
        dirnames[:] = sorted(name for name in dirnames if name not in EXCLUDED)
        for name in dirnames:
            if (directory / name).is_symlink():
                raise ValueError("Symbolic source directory: " + str(directory / name))
        for name in sorted(filenames):
            if name not in EXCLUDED:
                path = regular_file(directory / name)
                current[path.relative_to(NATIVE).as_posix()] = digest(path)
    tree_digest = hashlib.sha256(json.dumps(current, sort_keys=True, separators=(",", ":")).encode()).hexdigest()
    if (current != manifest.get("filesSHA256") or len(current) != manifest.get("copiedFileCount")
            or tree_digest != manifest.get("sourceTreeSHA256")):
        raise ValueError("The native files differ from the reviewed prepared-input hashes.")
    sys.path.insert(0, str(NATIVE / "scripts"))
    from generate_project import BUILD, VERSION
    if (manifest.get("nativeVersion"), manifest.get("nativeBuild")) != (VERSION, BUILD):
        raise ValueError("The native copy manifest version does not match the project.")
    return manifest


def child_file(directory, relative):
    path = PurePosixPath(relative)
    if path.is_absolute() or ".." in path.parts or not path.parts:
        raise ValueError("Invalid evidence path.")
    result = directory.joinpath(*path.parts)
    for parent in result.parents:
        if parent == directory:
            break
        if parent.is_symlink():
            raise ValueError("Symbolic evidence directory.")
    return regular_file(result)


def add_zip_file(archive, path, name):
    regular_file(path)
    entry = zipfile.ZipInfo(name, date_time=(1980, 1, 1, 0, 0, 0))
    entry.compress_type = zipfile.ZIP_DEFLATED
    entry.external_attr = 0o100644 << 16
    with path.open("rb") as source, archive.open(entry, "w", force_zip64=True) as destination:
        shutil.copyfileobj(source, destination, length=1024 * 1024)


def stage():
    copy_manifest = check_native_copy()
    version, build = copy_manifest["nativeVersion"], copy_manifest["nativeBuild"]
    ipa_name = f"KimikosDownloader-{version}-unsigned.ipa"
    evidence_name = f"KimikosDownloader-{version}-verification.zip"
    destination = ROOT / "eas-artifacts"
    if destination.exists() or destination.is_symlink():
        raise ValueError("Artifact staging already exists; refusing to replace it.")
    releases = sorted((NATIVE / "dist").glob(f"KimikosDownloader-{version}-local-*"))
    if len(releases) != 1 or releases[0].is_symlink() or not releases[0].is_dir():
        raise ValueError("Exactly one completed native release from this fresh build is required.")
    release = releases[0]
    ipa = regular_file(release / ipa_name)
    record = json.loads(regular_file(release / "build-record.json").read_text())
    manifest_path = regular_file(release / "source-manifest.json")
    checksums = regular_file(release / "SHA256SUMS")
    ipa_digest = digest(ipa)
    if (record.get("version") != version or record.get("build") != build
            or record.get("signed") is not False or record.get("signing") != "ad-hoc-app-group"
            or record.get("artifact") != ipa_name
            or record.get("sha256") != ipa_digest
            or checksums.read_text() != ipa_digest + "  " + ipa_name + "\n"):
        raise ValueError("The completed IPA does not match its unsigned native release record.")

    # Reuse the native gate's strict evidence parser. No external success flag
    # or merely present JSON file substitutes for executed tests and reports.
    import source_manifest
    import write_build_record
    native_manifest = source_manifest.verify_manifest(manifest_path, NATIVE)
    source = record.get("source", {})
    if (source.get("runID") != native_manifest["runID"]
            or source.get("sourceTreeSHA256") != native_manifest["sourceTreeSHA256"]
            or source.get("manifestSHA256") != digest(manifest_path)):
        raise ValueError("The native release record has mismatched source evidence.")
    runs = []
    for run in sorted((NATIVE / "build").glob("local-build.*")):
        candidate = run / "source-manifest.json"
        if run.is_dir() and not run.is_symlink() and candidate.is_file() and not candidate.is_symlink():
            if json.loads(candidate.read_text()).get("runID") == native_manifest["runID"]:
                runs.append(run)
    if len(runs) != 1:
        raise ValueError("The release must have one matching current native evidence directory.")
    run = runs[0]
    _, native_tests, portable_tests = write_build_record.local_evidence(run, NATIVE)
    if record.get("testCounts") != {"portable": portable_tests, "native": native_tests}:
        raise ValueError("Recorded test counts do not match the executed native gate.")
    for name, expected in record.get("evidenceSHA256", {}).items():
        if digest(child_file(run, name)) != expected:
            raise ValueError("Native evidence checksum mismatch: " + name)
    build_log = regular_file(ROOT / "eas-build.log")

    staged = Path(tempfile.mkdtemp(prefix=".eas-stage-", dir=ROOT))
    try:
        shutil.copyfile(ipa, staged / ipa_name)
        if digest(staged / ipa_name) != ipa_digest:
            raise ValueError("IPA changed during artifact staging.")
        with zipfile.ZipFile(staged / evidence_name, "w", compression=zipfile.ZIP_DEFLATED,
                             compresslevel=6, allowZip64=True) as archive:
            for name in ("build-record.json", "source-manifest.json", "SHA256SUMS"):
                add_zip_file(archive, release / name, name)
            add_zip_file(archive, ROOT / "native-copy-manifest.json", "native-copy-manifest.json")
            add_zip_file(archive, build_log, "eas-build.log")
            # Keep native fixture records, raw logs, xcresult bundles and six
            # rendered icons. Omit only compiled/intermediate app products.
            for directory, dirnames, filenames in os.walk(run):
                directory = Path(directory)
                dirnames[:] = sorted(name for name in dirnames if name not in {"DerivedData", "Payload", "package", "__pycache__"})
                for name in dirnames:
                    if (directory / name).is_symlink():
                        raise ValueError("Symbolic evidence directory: " + str(directory / name))
                for name in sorted(filenames):
                    path = directory / name
                    add_zip_file(archive, path, "run/" + path.relative_to(run).as_posix())
        with zipfile.ZipFile(staged / evidence_name) as archive:
            if archive.testzip() is not None:
                raise ValueError("Verification archive failed its CRC check.")
        if check_native_copy() != copy_manifest:
            raise ValueError("The native copy manifest changed during artifact staging.")
        if destination.exists() or destination.is_symlink():
            raise ValueError("Artifact staging appeared during this run; refusing to replace it.")
        os.rename(staged, destination)
    finally:
        if staged.exists():
            shutil.rmtree(staged)
    print(json.dumps({"status": "staged-after-full-native-gate", "ipaSHA256": ipa_digest,
                      "nativeFilesVerified": copy_manifest["copiedFileCount"],
                      "portableTests": portable_tests["executed"], "nativeTests": native_tests["executed"],
                      "artifacts": [ipa_name, evidence_name]}, sort_keys=True))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check-source", action="store_true")
    args = parser.parse_args()
    try:
        if args.check_source:
            manifest = check_native_copy()
            print("Prepared native source verified: " + str(manifest["copiedFileCount"]) +
                  " matching files; SHA-256 " + manifest["sourceTreeSHA256"])
        else:
            stage()
        return 0
    except (OSError, ValueError, TypeError, KeyError, zipfile.BadZipFile) as error:
        print("EAS artifact preparation failed: " + str(error), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
