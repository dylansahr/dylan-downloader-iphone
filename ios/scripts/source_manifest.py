#!/usr/bin/env python3
"""Bind one local build attempt to all of its checked source inputs."""
import argparse
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import re
import sys
import uuid


ROOT = Path(__file__).resolve().parent.parent
SOURCE_DIRECTORIES = ("KimikoCapture", "AudioCodecs",
    "DylanDownloader", "DylanDownloaderSafari", "RuntimeTests", "RuntimeSupport", "PermissionUITests",
    "Tests", "resources", "scripts",
)
PROJECT_FILES = (
    "Package.swift",
    "DylanDownloader.xcodeproj/project.pbxproj",
    "DylanDownloader.xcodeproj/xcshareddata/xcschemes/DylanDownloader.xcscheme",
    "DylanDownloader.xcodeproj/xcshareddata/xcschemes/BrowserRuntimeTests.xcscheme",
    "DylanDownloader.xcodeproj/xcshareddata/xcschemes/BrowserRuntimeDiagnostics.xcscheme",
    "DylanDownloader.xcodeproj/xcshareddata/xcschemes/PhotosPermissionUITests.xcscheme",
)
# Expected totals on macOS. The fixture scheme excludes the four live probes.
XCTEST_COUNTS = {
    "CoreTests": 243,
    "BrowserRuntimeTests": 159,
    "BrowserRuntimeDiagnostics": 163,
}


def source_hashes(root=ROOT):
    files = [root / name for name in PROJECT_FILES]
    for name in SOURCE_DIRECTORIES:
        directory = root / name
        if directory.is_symlink() or not directory.is_dir():
            raise ValueError("Missing or symbolic source directory: " + name)
        for path in directory.rglob("*"):
            relative = path.relative_to(root)
            if "__pycache__" in relative.parts or path.name == ".DS_Store":
                continue
            if path.is_symlink():
                raise ValueError("Source snapshots do not follow symbolic links: " + relative.as_posix())
            if path.is_file():
                files.append(path)
    hashes = {}
    for path in sorted(files):
        if path.is_symlink() or not path.is_file():
            raise ValueError("Missing or symbolic source file: " + str(path.relative_to(root)))
        hashes[path.relative_to(root).as_posix()] = hashlib.sha256(path.read_bytes()).hexdigest()
    return hashes


def tree_digest(hashes):
    encoded = json.dumps(hashes, sort_keys=True, separators=(",", ":")).encode("utf-8")
    return hashlib.sha256(encoded).hexdigest()


def create_manifest(destination, root=ROOT):
    hashes = source_hashes(root)
    manifest = {
        "schemaVersion": 1,
        "runID": uuid.uuid4().hex,
        "createdUTC": datetime.now(timezone.utc).isoformat(),
        "sourceTreeSHA256": tree_digest(hashes),
        "filesSHA256": hashes,
        "scope": "App, extension, shared resources, icons, tests, build scripts, package and shared Xcode project files",
    }
    # An existing attempt cannot be relabeled as a fresh one.
    with destination.open("x", encoding="utf-8") as stream:
        stream.write(json.dumps(manifest, indent=2, sort_keys=True) + "\n")
    return manifest


def verify_manifest(path, root=ROOT):
    if path.is_symlink() or not path.is_file() or path.stat().st_size > 1024 * 1024:
        raise ValueError("The local source manifest is missing or invalid.")
    manifest = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(manifest, dict) or manifest.get("schemaVersion") != 1:
        raise ValueError("Unsupported local source manifest.")
    run_id = manifest.get("runID")
    if not isinstance(run_id, str) or uuid.UUID(hex=run_id).hex != run_id:
        raise ValueError("Invalid local build attempt identifier.")
    hashes = manifest.get("filesSHA256")
    if not isinstance(hashes, dict) or manifest.get("sourceTreeSHA256") != tree_digest(hashes):
        raise ValueError("The local source manifest checksum is invalid.")
    current = source_hashes(root)
    if hashes != current:
        changed = sorted(name for name in set(hashes) | set(current) if hashes.get(name) != current.get(name))
        raise ValueError("Source changed during this build; start a new attempt: " + ", ".join(changed[:12]))
    return manifest


def xctest_summary(text, expected, label):
    summaries = list(re.finditer(
        r"Executed (\d+) tests?, with (?:(\d+) tests? skipped and )?(\d+) failures?(?: \((\d+) unexpected\))?",
        text,
    ))
    if not summaries:
        raise ValueError("Missing executed XCTest total for " + label)
    total, skipped, failures, unexpected = summaries[-1].groups()
    summary = {"expected": expected, "executed": int(total), "skipped": int(skipped or 0),
               "failures": int(failures), "unexpectedFailures": int(unexpected or 0)}
    if summary != {"expected": expected, "executed": expected, "skipped": 0,
                   "failures": 0, "unexpectedFailures": 0}:
        raise ValueError("Incomplete or failed XCTest gate for " + label + ": " + json.dumps(summary))
    return summary


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("operation", choices=("create", "check"))
    parser.add_argument("manifest", type=Path)
    args = parser.parse_args()
    try:
        manifest = create_manifest(args.manifest) if args.operation == "create" else verify_manifest(args.manifest)
        print("Local source snapshot: " + manifest["sourceTreeSHA256"] + " (" + str(len(manifest["filesSHA256"])) + " files)")
    except (OSError, ValueError, TypeError) as error:
        print("Source snapshot validation failed: " + str(error), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
