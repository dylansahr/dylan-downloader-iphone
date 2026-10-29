#!/usr/bin/env python3
"""Record reproducibility information next to a successfully checked IPA."""
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys


def output(*args):
    return subprocess.check_output(args, text=True).strip()


def main():
    ipa = Path(sys.argv[1]).resolve()
    root = Path(__file__).resolve().parent.parent
    digest = hashlib.sha256(ipa.read_bytes()).hexdigest()
    record = {
        "app": "Dylan Downloader", "version": "0.1.3", "signed": False,
        "createdUTC": datetime.now(timezone.utc).isoformat(),
        "artifact": ipa.name, "sha256": digest,
        "sourceCommit": os.environ.get("GITHUB_SHA") or None,
        "xcode": output("xcodebuild", "-version"),
        "swift": output("xcrun", "swift", "--version"),
        "iPhoneSDK": output("xcrun", "--sdk", "iphoneos", "--show-sdk-version"),
        "checksPassed": ["project metadata", "portable core tests", "iOS simulator compile", "unsigned iOS device compile", "IPA structural validation"],
        "checksNotPerformed": ["physical iPhone runtime behavior", "personal signing and installation", "X account sign-in success", "authenticated X download on the user's iPhone", "live Instagram Reel download"],
        "sourceSHA256": {p.relative_to(root).as_posix(): hashlib.sha256(p.read_bytes()).hexdigest()
                         for p in sorted((root / "DylanDownloader").rglob("*.swift"))},
    }
    # The workflow sets this only after the separate real simulator test gate
    # exits successfully. Local packaging alone must not claim runtime tests.
    if os.environ.get("DYLAN_BROWSER_RUNTIME_PASSED") == "1":
        record["checksPassed"].extend(["iOS simulator browser runtime tests", "live X post page commit and nonblank content in the iOS simulator"])
    (ipa.parent / "build-record.json").write_text(json.dumps(record, indent=2) + "\n")
    (ipa.parent / "SHA256SUMS").write_text(digest + "  " + ipa.name + "\n")
    print("Saved build-record.json and SHA256SUMS beside the IPA.")


if __name__ == "__main__":
    main()
