#!/usr/bin/env python3
"""Export native iOS icon appearances with the selected Xcode's Icon Composer.

This must run on macOS with Xcode. A successful report proves that Apple's
renderer accepted this document; these exports are not on-device screenshots.
"""
import argparse
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import re
import struct
import subprocess
import sys
import zlib


ROOT = Path(__file__).resolve().parent.parent
RENDITIONS = ("Default", "Dark", "ClearLight", "ClearDark", "TintedLight", "TintedDark")
SIZE = 1024


def utc_now():
    return datetime.now(timezone.utc).isoformat()


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def inspect_png(path):
    """Check exported PNG structure, CRCs, image data, and requested dimensions."""
    data = path.read_bytes()
    if not data.startswith(b"\x89PNG\r\n\x1a\n"):
        raise ValueError(f"Native preview is not a PNG: {path.name}")
    position, header, ended = 8, None, False
    compressed = bytearray()
    while position < len(data):
        if position + 12 > len(data):
            raise ValueError(f"Truncated PNG chunk: {path.name}")
        length = struct.unpack_from(">I", data, position)[0]
        end = position + length + 12
        if end > len(data):
            raise ValueError(f"Truncated PNG contents: {path.name}")
        tag = data[position + 4:position + 8]
        contents = data[position + 8:end - 4]
        crc = struct.unpack_from(">I", data, end - 4)[0]
        if zlib.crc32(tag + contents) & 0xffffffff != crc:
            raise ValueError(f"PNG checksum mismatch in {tag!r}: {path.name}")
        if tag == b"IHDR":
            if header is not None or position != 8 or length != 13:
                raise ValueError(f"Invalid PNG header: {path.name}")
            header = struct.unpack(">IIBBBBB", contents)
        elif tag == b"IDAT":
            compressed.extend(contents)
        elif tag == b"IEND":
            if length or end != len(data):
                raise ValueError(f"Invalid PNG ending: {path.name}")
            ended = True
            break
        position = end
    if header is None or header[:2] != (SIZE, SIZE):
        raise ValueError(f"Expected a {SIZE} x {SIZE} native preview: {path.name}; header={header!r}")
    if not ended or not compressed:
        raise ValueError(f"Native preview has no complete image data: {path.name}")
    decoder = zlib.decompressobj()
    # A 1024px, 16-bit RGBA PNG is under 9 MiB when decompressed.
    pixels = decoder.decompress(bytes(compressed), 16 * 1024 * 1024)
    if not pixels or not decoder.eof or decoder.unused_data or decoder.unconsumed_tail:
        raise ValueError(f"Incomplete or oversized PNG pixels: {path.name}")
    width, height, depth, color, compression, filtering, interlace = header
    channels = {0: 1, 2: 3, 3: 1, 4: 2, 6: 4}.get(color)
    valid_depths = {0: (1, 2, 4, 8, 16), 2: (8, 16), 3: (1, 2, 4, 8), 4: (8, 16), 6: (8, 16)}
    if channels is None or depth not in valid_depths[color] or compression or filtering or interlace not in (0, 1):
        raise ValueError(f"Unsupported PNG pixel format: {path.name}; header={header!r}")
    if not interlace:
        row_size = (width * channels * depth + 7) // 8 + 1
        if len(pixels) != row_size * height or any(pixels[n] > 4 for n in range(0, len(pixels), row_size)):
            raise ValueError(f"Invalid PNG scanlines: {path.name}")
    return {"file": path.name, "width": width, "height": height,
            "bitDepth": depth, "colorType": color, "bytes": len(data), "sha256": sha256(data)}


def run_logged(command, output_dir, log_name, report, timeout=120):
    entry = {"argv": [str(item) for item in command], "log": log_name}
    report["commands"].append(entry)
    try:
        result = subprocess.run(command, capture_output=True, text=True, errors="replace", timeout=timeout)
        entry["returnCode"] = result.returncode
        captured = result.stdout + ("\n--- stderr ---\n" + result.stderr if result.stderr else "")
        (output_dir / log_name).write_text(captured, encoding="utf-8")
    except subprocess.TimeoutExpired as error:
        entry["timedOutAfterSeconds"] = timeout
        captured = b"\n".join(part if isinstance(part, bytes) else part.encode()
                              for part in (error.stdout, error.stderr) if part)
        (output_dir / log_name).write_bytes(captured)
        raise ValueError(f"Native icon command timed out after {timeout}s; see {log_name}") from error
    if result.returncode:
        excerpt = captured.strip()[-2500:]
        raise ValueError(f"Native icon command exited {result.returncode}; see {log_name}:\n{excerpt}")
    return captured


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--icon", type=Path, default=ROOT / "DylanDownloader/AppIcon.icon")
    parser.add_argument("--output-dir", type=Path, default=ROOT / "build/icon-previews")
    args = parser.parse_args()
    icon, output_dir = args.icon.resolve(), args.output_dir.resolve()
    output_dir.mkdir(parents=True, exist_ok=True)
    report_path = output_dir / "icon-preview-record.json"
    report = {"status": "failed", "startedUTC": utc_now(), "platform": "iOS",
              "requestedSize": [SIZE, SIZE], "requestedRenditions": list(RENDITIONS),
              "sourceIcon": str(icon), "sourceSHA256": {}, "commands": [], "previews": []}
    try:
        # Never mistake an export from an earlier attempt for a new native render.
        for rendition in RENDITIONS:
            (output_dir / f"{rendition}.png").unlink(missing_ok=True)
        manifest = icon / "icon.json"
        document = json.loads(manifest.read_text(encoding="utf-8"))
        sources = [manifest] + sorted(p for p in (icon / "Assets").rglob("*") if p.is_file())
        if len(sources) < 2:
            raise ValueError("Icon Composer document has no foreground assets.")
        for group in document.get("groups", []):
            for layer in group.get("layers", []):
                name = layer.get("image-name")
                if name and not (icon / "Assets" / name).is_file():
                    raise ValueError(f"Missing Icon Composer foreground asset: {name}")
        report["sourceSHA256"] = {p.relative_to(icon).as_posix(): sha256(p.read_bytes()) for p in sources}
        if sys.platform != "darwin":
            raise ValueError("Native icon previews require macOS and Xcode; no simulated or substitute renders were created.")
        selected = run_logged(["xcode-select", "-p"], output_dir, "xcode-select.txt", report, timeout=15).strip()
        developer_dir = Path(selected).resolve()
        tool = developer_dir.parent / "Applications/Icon Composer.app/Contents/Executables/ictool"
        report["developerDirectory"], report["renderer"] = str(developer_dir), str(tool)
        if not tool.is_file() or not os.access(tool, os.X_OK):
            raise ValueError(f"The selected Xcode does not contain executable Icon Composer ictool: {tool}")
        help_text = run_logged([str(tool), "--help"], output_dir, "ictool-help.txt", report, timeout=30)
        required_flags = ("--export-image", "--output-file", "--platform", "--rendition", "--width", "--height", "--scale")
        advertised = set(re.findall(r"--[a-z][a-z0-9-]*", help_text))
        missing = sorted(set(required_flags) - advertised)
        if missing:
            raise ValueError("Selected ictool does not advertise required export options: " + ", ".join(missing)
                             + ". Inspect ictool-help.txt; no unknown flags were passed.")
        for rendition in RENDITIONS:
            destination = output_dir / f"{rendition}.png"
            command = [str(tool), str(icon), "--export-image", "--output-file", str(destination),
                       "--platform", "iOS", "--rendition", rendition,
                       "--width", str(SIZE), "--height", str(SIZE), "--scale", "1"]
            print(f"Rendering native iOS appearance: {rendition}", flush=True)
            run_logged(command, output_dir, f"ictool-{rendition}.txt", report)
            preview = inspect_png(destination)
            preview["rendition"] = rendition
            report["previews"].append(preview)
        report["status"] = "passed"
        print(f"Verified {len(RENDITIONS)} native {SIZE}px iOS icon renders in {output_dir}.")
        return 0
    except (OSError, ValueError, struct.error, zlib.error) as error:
        report["error"] = str(error)
        print("Native icon preview validation failed: " + str(error), file=sys.stderr)
        return 1
    finally:
        report["finishedUTC"] = utc_now()
        report_path.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    sys.exit(main())
