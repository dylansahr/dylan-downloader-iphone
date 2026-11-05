#!/usr/bin/env python3
"""Prepare native layered artwork and preserve the earlier opaque icon assets.

Requires Pillow only when regenerating assets. Normal builds use the committed
PNGs and do not need Pillow. iOS applies the icon's rounded-corner mask.
"""
import json
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parent.parent
SOURCE = ROOT / "resources/AppIcon-source.png"
FOREGROUND = ROOT / "resources/AppIcon-foreground.png"
NATIVE_LAYER = ROOT / "DylanDownloader/AppIcon.icon/Assets/Dylan-character.png"
ICON = ROOT / "DylanDownloader/Assets.xcassets/AppIcon.appiconset"


def main():
    try:
        from PIL import Image
    except ImportError:
        raise SystemExit("Icon regeneration requires Pillow: python3 -m pip install Pillow")

    if not SOURCE.is_file():
        raise SystemExit("Missing user-approved artwork: resources/AppIcon-source.png")
    catalog = json.loads((ICON / "Contents.json").read_text(encoding="utf-8"))
    sizes = {}
    for entry in catalog["images"]:
        width, height = entry["size"].split("x")
        if width != height:
            raise SystemExit("Every app icon must be square.")
        pixels = int(width) * int(entry["scale"].rstrip("x"))
        filename = entry["filename"]
        if filename != f"Icon-{pixels}.png":
            raise SystemExit("Unexpected icon filename: " + filename)
        sizes[filename] = pixels

    with Image.open(SOURCE) as source:
        source.load()
        if source.size != (1024, 1024) or source.mode != "RGB":
            raise SystemExit("The approved source must be a 1024x1024 opaque RGB PNG.")
        for filename, pixels in sorted(sizes.items()):
            if pixels == 1024:
                (ICON / filename).write_bytes(SOURCE.read_bytes())
                continue
            resized = source.resize((pixels, pixels), Image.Resampling.LANCZOS)
            # A fresh RGB image carries pixels only, without source metadata.
            icon = Image.new("RGB", (pixels, pixels))
            icon.paste(resized)
            icon.save(ICON / filename, format="PNG", optimize=True)
    print(f"Generated {len(sizes)} opaque icons from the approved artwork.")
    # Background extraction and canvas preparation are authored assets. Copy
    # the canonical 1024px RGBA bytes without compositing or losing alpha.
    with Image.open(FOREGROUND) as foreground:
        foreground.load()
        if foreground.mode != "RGBA" or foreground.size != (1024, 1024):
            raise SystemExit("The authored foreground must be a 1024px square RGBA PNG.")
        if foreground.getchannel("A").getextrema() != (0, 255):
            raise SystemExit("The foreground needs transparent background and opaque artwork.")
        NATIVE_LAYER.parent.mkdir(parents=True, exist_ok=True)
        pending = NATIVE_LAYER.with_suffix(".png.pending")
        pending.write_bytes(FOREGROUND.read_bytes())
        pending.replace(NATIVE_LAYER)
    print("Prepared the transparent native foreground. Icon Composer supplies appearance backgrounds and glass.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
