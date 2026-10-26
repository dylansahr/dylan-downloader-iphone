#!/usr/bin/env python3
"""Render the original download glyph with Python's standard library only.

No downloaded artwork, image model, font, or third-party raster library is used.
The shipped RGB PNGs are opaque; iOS applies the icon's corner mask.
"""
import json
import math
from pathlib import Path
import struct
import zlib

ROOT = Path(__file__).resolve().parent.parent
ASSETS = ROOT / "DylanDownloader/Assets.xcassets"
ICON = ASSETS / "AppIcon.appiconset"
SEGMENTS = [(512, 236, 512, 600), (366, 454, 512, 600), (512, 600, 658, 454),
            (290, 690, 290, 766), (290, 766, 734, 766), (734, 766, 734, 690)]


def segment_distance(x, y, x1, y1, x2, y2):
    dx, dy = x2 - x1, y2 - y1
    t = max(0, min(1, ((x - x1) * dx + (y - y1) * dy) / (dx * dx + dy * dy)))
    return math.hypot(x - x1 - t * dx, y - y1 - t * dy)


def chunk(tag, data):
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xffffffff)


def render(size):
    raw = bytearray()
    scale = 1024 / size
    for row in range(size):
        raw.append(0)
        y = (row + 0.5) * scale
        fraction = row / max(1, size - 1)
        background = [7 + 9 * fraction, 22 + 14 * fraction, 33 + 16 * fraction]
        for col in range(size):
            x = (col + 0.5) * scale
            distance = min(segment_distance(x, y, *line) for line in SEGMENTS)
            coverage = max(0, min(1, (37 - distance) / scale + 0.5))
            raw.extend(round(a * (1 - coverage) + b * coverage) for a, b in zip(background, (180, 244, 209)))
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", size, size, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(bytes(raw), 9)) + chunk(b"IEND", b"")


def write_json(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, indent=2) + "\n", encoding="utf-8")


def main():
    ICON.mkdir(parents=True, exist_ok=True)
    images = []
    sizes = set()
    for points in (20, 29, 40, 60):
        for scale in (2, 3):
            pixels = points * scale
            sizes.add(pixels)
            images.append({"filename": f"Icon-{pixels}.png", "idiom": "iphone", "scale": f"{scale}x", "size": f"{points}x{points}"})
    sizes.add(1024)
    images.append({"filename": "Icon-1024.png", "idiom": "ios-marketing", "scale": "1x", "size": "1024x1024"})
    for size in sorted(sizes):
        (ICON / f"Icon-{size}.png").write_bytes(render(size))
    write_json(ICON / "Contents.json", {"images": images, "info": {"author": "DylanDownloader", "version": 1}})
    write_json(ASSETS / "Contents.json", {"info": {"author": "DylanDownloader", "version": 1}})
    for name, rgb in (("AccentColor", (180, 244, 209)), ("LaunchBackground", (7, 22, 33))):
        components = {key: f"{value / 255:.6f}" for key, value in zip(("red", "green", "blue"), rgb)}
        components["alpha"] = "1.000000"
        write_json(ASSETS / f"{name}.colorset/Contents.json", {"colors": [{"idiom": "universal", "color": {"color-space": "srgb", "components": components}}], "info": {"author": "DylanDownloader", "version": 1}})
    print("Rendered opaque app icons and the two color assets.")


if __name__ == "__main__":
    main()
