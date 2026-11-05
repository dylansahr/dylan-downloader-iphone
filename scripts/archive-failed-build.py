#!/usr/bin/env python3
"""Preserve a failed native run for diagnosis; never publish an application."""
import json
import os
from pathlib import Path
import zipfile

ROOT = Path(__file__).resolve().parent.parent
DESTINATION = ROOT / "eas-failure-diagnostics.zip"
EXCLUDED = {"DerivedData", "Payload", "package", "__pycache__", ".build", "dist"}


def main():
    if DESTINATION.exists() or DESTINATION.is_symlink():
        raise SystemExit("Refusing to overwrite earlier failure evidence.")
    files = []
    for name in ("eas-build.log", "native-copy-manifest.json"):
        path = ROOT / name
        if path.is_file() and not path.is_symlink():
            files.append(path)
    for run in sorted((ROOT / "ios/build").glob("local-build.*")):
        if run.is_symlink() or not run.is_dir():
            continue
        for directory, names, filenames in os.walk(run):
            directory = Path(directory)
            names[:] = sorted(name for name in names
                              if name not in EXCLUDED and not (directory / name).is_symlink())
            for name in sorted(filenames):
                path = directory / name
                if path.is_file() and not path.is_symlink() and path.suffix != ".ipa":
                    files.append(path)
    with zipfile.ZipFile(DESTINATION, "x", compression=zipfile.ZIP_DEFLATED) as archive:
        archive.writestr("FAILED-BUILD.json", json.dumps({
            "status": "failed-native-gate", "installableApplication": False,
            "note": "Diagnostic evidence only. This archive is not a successful release.",
        }, indent=2) + "\n")
        for path in files:
            archive.write(path, path.relative_to(ROOT).as_posix())
    print("Saved failed-build diagnostics:", len(files), "files;", DESTINATION.stat().st_size, "bytes")


if __name__ == "__main__":
    main()
