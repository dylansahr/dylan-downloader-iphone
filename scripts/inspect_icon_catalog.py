#!/usr/bin/env python3
"""Verify native icon-stack and dark renditions in Apple's compiled catalog."""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import subprocess
import sys

ROOT = Path(__file__).resolve().parent.parent


def require(value, message):
    if not value:
        raise ValueError(message)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    args = parser.parse_args()
    evidence = ROOT / "build/icon-previews"
    evidence.mkdir(parents=True, exist_ok=True)
    catalog = args.app / "Assets.car"
    try:
        require(catalog.is_file(), "The compiled app asset catalog is missing.")
        info = plistlib.loads((args.app / "Info.plist").read_bytes())
        primary = info.get("CFBundleIcons", {}).get("CFBundlePrimaryIcon", {})
        require(primary.get("CFBundleIconName") == "AppIcon", "Unexpected selected primary icon: " + repr(primary))
        tool = Path("/usr/bin/assetutil")
        require(tool.is_file(), "Apple assetutil is required to inspect the compiled native icon.")
        result = subprocess.run([str(tool), "--info", str(catalog)], capture_output=True,
                                text=True, timeout=90, check=True)
        (evidence / "compiled-assets.json").write_text(result.stdout)
        entries = json.loads(result.stdout)
        require(isinstance(entries, list), "Unexpected assetutil output.")
        icon_entries = [entry for entry in entries if isinstance(entry, dict)
                        and "appicon" in json.dumps(entry).lower()]
        kinds = sorted({str(entry.get("AssetType", "")) for entry in icon_entries})
        print("Compiled primary icon metadata: " + json.dumps(primary))
        print("Compiled icon rendition types: " + json.dumps(kinds))
        # Asset type labels differ across Apple tool releases; both labels
        # represent the native multilayer icon rather than a bitmap fallback.
        native = [entry for entry in icon_entries
                  if "".join(c for c in str(entry.get("AssetType", "")).lower() if c.isalnum())
                  in {"iconstack", "iconimagestack"}]
        dark = [entry for entry in icon_entries if "dark" in json.dumps(entry).lower()]
        require(native, "No compiled AppIcon icon stack found. See compiled-assets.json; types=" + repr(kinds))
        require(dark, "No compiled dark AppIcon rendition found. See compiled-assets.json.")
        summary = {"status": "passed", "catalogSHA256": hashlib.sha256(catalog.read_bytes()).hexdigest(),
                   "primaryIcon": primary, "nativeIconStackEntries": native,
                   "darkRenditionCount": len(dark), "iconRenditionTypes": kinds}
        (evidence / "compiled-icon-record.json").write_text(json.dumps(summary, indent=2) + "\n")
        print("Verified a native AppIcon stack, dark appearance and selected primary icon.")
        return 0
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        print("Compiled native icon validation failed: " + str(error), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
