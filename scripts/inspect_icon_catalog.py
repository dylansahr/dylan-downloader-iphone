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


def inspect_entries(entries):
    """Validate the actual hierarchy, including older assetutil's Unknown label.

    Xcode 26.3 produces CoreUI 972 catalogs. macOS 15's assetutil 918 can
    enumerate their composition records but cannot name the new record type.
    Requiring a complete composition plus separate foreground/material assets
    is stronger than accepting any single entry merely called an icon stack.
    """
    require(isinstance(entries, list), "Unexpected assetutil output.")
    entries = [entry for entry in entries if isinstance(entry, dict)]
    appearances = {"UIAppearanceLight", "UIAppearanceDark", "ISAppearanceTintable"}
    native_types = {"Unknown", "Icon Image Stack", "IconImageStack", "iconstack"}
    compositions = {}
    for name in ("AppIcon", "AppIcon/Group"):
        nodes = [entry for entry in entries if entry.get("Name") == name
                 and entry.get("AssetType") in native_types]
        require(len(nodes) == 3 and {entry.get("Appearance") for entry in nodes} == appearances,
                "Missing light/dark/mono composition records for " + name)
        require(all(entry.get("SizeOnDisk", 0) > 0 and entry.get("SHA1Digest")
                    and entry.get("Idiom") == "universal" and entry.get("Scale") == 1 for entry in nodes),
                "Empty compiled icon composition: " + name)
        compositions[name] = nodes
    root_digests = {entry["Appearance"]: entry["SHA1Digest"] for entry in compositions["AppIcon"]}
    require(root_digests["UIAppearanceLight"] != root_digests["UIAppearanceDark"],
            "The light and dark icon compositions must differ.")
    foreground = [entry for entry in entries if entry.get("Name") == "AppIcon_Assets/Dylan-character"
                  and entry.get("AssetType") == "Image"]
    require(len(foreground) == 1 and foreground[0].get("Opaque") is False
            and foreground[0].get("Encoding") == "ARGB"
            and (foreground[0].get("PixelWidth"), foreground[0].get("PixelHeight")) == (1024, 1024),
            "The compiled native icon must retain its separate 1024px transparent character layer.")
    colors = [entry.get("Color components") for entry in entries
              if entry.get("AssetType") == "Color" and entry.get("Colorspace") == "srgb"
              and str(entry.get("Name", "")).startswith("AppIcon_Assets/")]
    require([1, 1, 1, 1] in colors and [0, 0, 0, 1] in colors,
            "Separate white and black icon materials are missing.")
    fallback = [entry for entry in entries if entry.get("Name") == "AppIcon"
                and entry.get("AssetType") == "Icon Image" and entry.get("Idiom") == "phone"]
    require({None, "UIAppearanceDark", "ISAppearanceTintable"}.issubset({entry.get("Appearance") for entry in fallback}),
            "Default, dark and mono compatibility icon images are required.")
    return {"nativeIconStackEntries": compositions["AppIcon"],
            "nativeGroupEntries": compositions["AppIcon/Group"],
            "transparentForeground": foreground[0], "backgroundColors": colors,
            "darkRenditionCount": sum(entry.get("Appearance") == "UIAppearanceDark" for entry in fallback),
            "validationMethod": "complete light/dark/mono layered hierarchy, separate RGBA foreground and white/black materials"}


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
        checked = inspect_entries(entries)
        summary = {"status": "passed", "catalogSHA256": hashlib.sha256(catalog.read_bytes()).hexdigest(),
                   "primaryIcon": primary, "iconRenditionTypes": kinds,
                   "catalogToolVersions": {key: entries[0].get(key) for key in ("CoreUIVersion", "DumpToolVersion", "AssetStorageVersion")},
                   **checked}
        (evidence / "compiled-icon-record.json").write_text(json.dumps(summary, indent=2) + "\n")
        print("Verified a native AppIcon stack, dark appearance and selected primary icon.")
        return 0
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        print("Compiled native icon validation failed: " + str(error), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
