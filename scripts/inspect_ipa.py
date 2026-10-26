#!/usr/bin/env python3
"""Check the unsigned IPA structure, arm64 Mach-O header and bundle metadata."""
import argparse
from pathlib import PurePosixPath
import plistlib
import struct
import sys
import zipfile


def validate(path):
    prefix = "Payload/DylanDownloader.app/"
    with zipfile.ZipFile(path) as archive:
        entries = archive.namelist()
        if len(entries) != len(set(entries)):
            raise ValueError("Duplicate ZIP entries")
        for name in entries:
            part = PurePosixPath(name)
            if part.is_absolute() or ".." in part.parts or "\\" in name:
                raise ValueError("Unsafe archive path")
            if not name.startswith("Payload/"):
                raise ValueError("IPA must contain only Payload/")
            if name.endswith("embedded.mobileprovision") or "/_CodeSignature/" in name:
                raise ValueError("Expected an unsigned app without a provisioning profile")
        info = plistlib.loads(archive.read(prefix + "Info.plist"))
        if info.get("CFBundleExecutable") != "DylanDownloader" or info.get("CFBundlePackageType") != "APPL":
            raise ValueError("Unexpected app bundle metadata")
        if info.get("CFBundleSupportedPlatforms") != ["iPhoneOS"]:
            raise ValueError("The bundle is not an iPhone device build")
        if info.get("UIDeviceFamily") != [1]:
            raise ValueError("Expected an iPhone app")
        if info.get("MinimumOSVersion") != "17.0":
            raise ValueError("Unexpected minimum iOS version")
        with archive.open(prefix + "DylanDownloader") as executable:
            header = executable.read(32)
        if len(header) < 32 or struct.unpack("<II", header[:8]) != (0xfeedfacf, 0x0100000c):
            raise ValueError("The executable is not a thin arm64 Mach-O binary")
        if not any(name == prefix + "Assets.car" for name in entries):
            raise ValueError("Compiled asset catalog is missing")
        if archive.testzip() is not None:
            raise ValueError("IPA ZIP checksum verification failed")
        return info


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ipa")
    args = parser.parse_args()
    try:
        info = validate(args.ipa)
        print(f"Validated unsigned iPhone IPA: {info['CFBundleIdentifier']} {info['CFBundleShortVersionString']} (arm64, iOS 17+).")
        return 0
    except (OSError, ValueError, KeyError, zipfile.BadZipFile) as error:
        print("IPA validation failed: " + str(error), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
