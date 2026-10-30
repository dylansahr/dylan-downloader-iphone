#!/usr/bin/env python3
"""Validate portable project metadata without pretending to compile iOS code."""
import json
from pathlib import Path
import plistlib
import re
import struct
import sys
import xml.etree.ElementTree as ET
import zlib

sys.dont_write_bytecode = True
import generate_project

ROOT = Path(__file__).resolve().parent.parent


def require(condition, message):
    if not condition:
        raise ValueError(message)


def read_png(path, expected, color_type=2):
    data = path.read_bytes()
    require(data[:8] == b"\x89PNG\r\n\x1a\n", "Invalid PNG: " + str(path))
    position, compressed = 8, bytearray()
    header = None
    ended = False
    while position < len(data):
        require(position + 12 <= len(data), "Truncated PNG chunk: " + str(path))
        length = struct.unpack(">I", data[position:position + 4])[0]
        require(position + 12 + length <= len(data), "Truncated PNG content: " + str(path))
        tag = data[position + 4:position + 8]
        content = data[position + 8:position + 8 + length]
        checksum = struct.unpack(">I", data[position + 8 + length:position + 12 + length])[0]
        require(zlib.crc32(tag + content) & 0xffffffff == checksum, "PNG checksum mismatch: " + str(path))
        if tag == b"IHDR":
            require(header is None and position == 8, "Unexpected PNG header: " + str(path))
            header = struct.unpack(">IIBBBBB", content)
        elif tag == b"IDAT":
            compressed.extend(content)
        elif tag == b"IEND":
            require(not content and position + 12 == len(data), "Unexpected PNG ending: " + str(path))
            ended = True
            break
        position += length + 12
    mode = "opaque RGB" if color_type == 2 else "RGBA"
    require(ended and header == (expected, expected, 8, color_type, 0, 0, 0),
            f"Expected a complete {expected}x{expected} {mode} PNG: " + str(path))
    channels = 3 if color_type == 2 else 4
    pixels = zlib.decompress(compressed)
    require(len(pixels) == expected * (expected * channels + 1), "Incomplete PNG pixels: " + str(path))
    return pixels


def check_png(path, expected):
    # Compatibility icon images remain fully opaque RGB, as in 0.1.7.
    read_png(path, expected)


def check_transparent_character(path, expected=1024):
    """Decode alpha using only the standard library; preserve white artwork."""
    encoded = read_png(path, expected, color_type=6)
    stride = expected * 4
    previous = bytearray(stride)
    alpha_rows = []
    for y in range(expected):
        offset = y * (stride + 1)
        filter_kind = encoded[offset]
        require(filter_kind in range(5), "Invalid PNG row filter: " + str(path))
        row = bytearray(encoded[offset + 1:offset + 1 + stride])
        for x in range(stride):
            left = row[x - 4] if x >= 4 else 0
            above = previous[x]
            upper_left = previous[x - 4] if x >= 4 else 0
            if filter_kind == 1:
                prediction = left
            elif filter_kind == 2:
                prediction = above
            elif filter_kind == 3:
                prediction = (left + above) // 2
            elif filter_kind == 4:
                estimate = left + above - upper_left
                distances = (abs(estimate - left), abs(estimate - above), abs(estimate - upper_left))
                prediction = (left, above, upper_left)[distances.index(min(distances))]
            else:
                prediction = 0
            row[x] = (row[x] + prediction) & 0xff
        alpha_rows.append(row[3::4])
        previous = row
    require(not any(alpha_rows[0]) and not any(alpha_rows[-1])
            and all(row[0] == 0 and row[-1] == 0 for row in alpha_rows),
            "The character must have a fully transparent outer border: " + str(path))
    # Authored extraction can have 250-254 alpha on otherwise solid artwork.
    # Require substantial >=98% opaque content, not an empty/faint layer.
    require(sum(sum(value >= 250 for value in row) for row in alpha_rows) >= expected * expected // 20,
            "The foreground must retain a clearly visible character: " + str(path))


def check_native_icon(project):
    relative = "DylanDownloader/AppIcon.icon"
    icon = ROOT / relative
    manifest = json.loads((icon / "icon.json").read_text(encoding="utf-8"))
    backgrounds = {}
    if "fill" in manifest:
        backgrounds[None] = manifest["fill"]
    for specialization in manifest.get("fill-specializations", []):
        appearance = specialization.get("appearance")
        require(appearance in (None, "dark") and appearance not in backgrounds,
                "The icon background must define one default fill and one dark fill.")
        backgrounds[appearance] = specialization["value"]
    require(set(backgrounds) == {None, "dark"}, "Light and dark icon background fills are required.")
    for appearance, expected in ((None, (1.0, 1.0, 1.0, 1.0)), ("dark", (0.0, 0.0, 0.0, 1.0))):
        fill = backgrounds[appearance]
        require(isinstance(fill, dict) and set(fill) == {"solid"}, "Icon backgrounds must use the reviewed solid fills.")
        color_space, channels = fill["solid"].split(":", 1)
        require(color_space == "srgb" and tuple(float(value) for value in channels.split(",")) == expected,
                "The icon background must be opaque sRGB white in light mode and black in dark mode.")
    groups = manifest["groups"]
    require(len(groups) == 1 and groups[0].get("hidden", False) is False,
            "The icon must contain one visible character group.")
    group = groups[0]
    require(group.get("translucency") == {"enabled": False, "value": 0.5},
            "The character group must retain the reviewed opaque foreground material.")
    layers = group["layers"]
    require(len(layers) == 1, "The icon must contain one reviewed character layer.")
    layer = layers[0]
    require(layer.get("image-name") == "Dylan-character.png" and layer.get("fill") == "automatic"
            and layer.get("glass") is True and layer.get("opacity") == 1
            and layer.get("hidden", False) is False,
            "The native icon must use the visible, full-opacity character layer with automatic fill and glass enabled.")
    assets = icon / "Assets"
    require({p.relative_to(assets).as_posix() for p in assets.rglob("*") if p.is_file()} == {"Dylan-character.png"},
            "Unexpected or missing native icon assets.")
    check_transparent_character(assets / layer["image-name"])
    require(manifest.get("supported-platforms", {}).get("squares") == "shared",
            "The native icon must support the shared square app-icon platform.")
    require((ROOT / "resources/AppIcon-foreground.png").is_file(), "The transparent foreground source is missing.")
    require((assets / layer["image-name"]).read_bytes() == (ROOT / "resources/AppIcon-foreground.png").read_bytes(),
            "The native foreground must match the canonical transparent artwork.")

    def object_body(key):
        uid = generate_project.identifier(key)
        match = re.search(r'"' + re.escape(uid) + r'" = \{\n(.*?)\n\t\t\};', project, re.DOTALL)
        require(match is not None, "Missing Xcode icon object: " + key)
        return match.group(1)

    reference = object_body("file:" + relative)
    require('"lastKnownFileType" = "folder.iconcomposer.icon";' in reference
            and '"path" = "' + relative + '";' in reference,
            "Xcode must recognize AppIcon.icon as a native Icon Composer resource.")
    build = object_body("build:" + relative)
    require('"fileRef" = "' + generate_project.identifier("file:" + relative) + '";' in build,
            "The native icon build file must reference the reviewed icon package.")
    require('"' + generate_project.identifier("build:" + relative) + '"' in object_body("phase:resources"),
            "The native icon must belong to the app's resource build phase.")
    require(project.count('"ASSETCATALOG_COMPILER_APPICON_NAME" = "AppIcon";') == 2,
            "Both app configurations must select the reviewed primary icon.")


def main():
    try:
        project, sources, target = generate_project.project_contents()
        require((ROOT / "DylanDownloader.xcodeproj/project.pbxproj").read_text() == project,
                "Xcode project is stale. Run python3 scripts/generate_project.py")
        scheme_path = ROOT / "DylanDownloader.xcodeproj/xcshareddata/xcschemes/DylanDownloader.xcscheme"
        require(scheme_path.read_text() == generate_project.scheme_contents(target), "Shared scheme is stale.")
        scheme = ET.parse(scheme_path)
        for reference in scheme.iter("BuildableReference"):
            require(reference.get("BlueprintIdentifier") == target, "Scheme points to a missing target.")
        runtime_target = generate_project.identifier("target:runtime-tests")
        for name, live in (("BrowserRuntimeTests", False), ("BrowserRuntimeDiagnostics", True)):
            runtime_path = ROOT / f"DylanDownloader.xcodeproj/xcshareddata/xcschemes/{name}.xcscheme"
            require(runtime_path.read_text() == generate_project.runtime_scheme_contents(target, live=live),
                    name + " scheme is stale.")
            runtime_scheme = ET.parse(runtime_path)
            require(all(r.get("BlueprintIdentifier") in (target, runtime_target)
                        for r in runtime_scheme.iter("BuildableReference")), name + " points to an unknown target.")
            testable = runtime_scheme.find(".//TestableReference/BuildableReference")
            require(testable is not None and testable.get("BlueprintIdentifier") == runtime_target,
                    name + " must test the hosted runtime bundle.")
        with (ROOT / "DylanDownloader/Info.plist").open("rb") as stream:
            info = plistlib.load(stream)
        require(info.get("CFBundleDisplayName") == "Dylan Downloader", "Unexpected app name.")
        require(info.get("CFBundleShortVersionString") == "$(MARKETING_VERSION)"
                and info.get("CFBundleVersion") == "$(CURRENT_PROJECT_VERSION)",
                "The app version must use the reviewed target settings.")
        require(info.get("UIFileSharingEnabled") is True and info.get("LSSupportsOpeningDocumentsInPlace") is True, "Files integration is disabled.")
        require("NSAppTransportSecurity" not in info, "The app must retain the default App Transport Security policy.")
        require("WKAppBoundDomains" not in info, "The browser must support the user's chosen HTTPS domains.")
        require("NSPhotoLibraryUsageDescription" not in info, "Full photo-library read access is not needed.")
        require(bool(info.get("NSPhotoLibraryAddUsageDescription")), "The system share sheet needs an add-only photo description.")
        require("UIBackgroundModes" not in info, "Background URLSession transfers do not need unrelated background execution modes.")
        with (ROOT / "DylanDownloaderSafari/Info.plist").open("rb") as stream:
            extension_info = plistlib.load(stream)
        require(extension_info.get("CFBundleDisplayName") == "Save with Dylan", "Unexpected Safari action name.")
        require(extension_info.get("CFBundlePackageType") == "XPC!", "The Safari action must be an app extension bundle.")
        require(extension_info.get("CFBundleShortVersionString") == "$(MARKETING_VERSION)"
                and extension_info.get("CFBundleVersion") == "$(CURRENT_PROJECT_VERSION)",
                "The Safari action must share the app's marketing/build versions.")
        extension = extension_info.get("NSExtension", {})
        require(extension.get("NSExtensionPointIdentifier") == "com.apple.share-services", "The browser Share extension uses the wrong extension point.")
        require(not any(key in extension_info for key in ("CFBundleIconFile", "CFBundleIconFiles", "CFBundleIcons", "CFBundleSymbolName")),
                "The Share extension must inherit the containing app's reviewed icon without an override.")
        require(extension.get("NSExtensionPrincipalClass") == "$(PRODUCT_MODULE_NAME).ActionViewController",
                "The Safari action principal class is incorrect.")
        require("NSExtensionMainStoryboard" not in extension, "The Safari action uses its reviewed programmatic controller.")
        attributes = extension.get("NSExtensionAttributes", {})
        require(attributes.get("NSExtensionJavaScriptPreprocessingFile") == "SafariMedia", "The Safari preprocessor resource is incorrect.")
        activation = attributes.get("NSExtensionActivationRule", {})
        require(isinstance(activation, dict)
                and activation.get("NSExtensionActivationDictionaryVersion") == 2
                and activation.get("NSExtensionActivationUsesStrictMatching") is True
                and activation.get("NSExtensionActivationSupportsWebPageWithMaxCount") == 1
                and set(activation) == {
                    "NSExtensionActivationDictionaryVersion", "NSExtensionActivationUsesStrictMatching",
                    "NSExtensionActivationSupportsWebPageWithMaxCount", "NSExtensionActivationSupportsWebURLWithMaxCount"
                }
                and activation.get("NSExtensionActivationSupportsWebURLWithMaxCount") == 1,
                "The browser Share extension must use strict version-2 matching for one webpage or web URL, including mixed representations.")
        require("NSAppTransportSecurity" not in extension_info and "UIBackgroundModes" not in extension_info,
                "The foreground Safari action must retain HTTPS defaults without background modes.")
        require(not list((ROOT / "DylanDownloaderSafari").glob("*.entitlements")),
                "This foreground Safari action must not require additional signing entitlements.")
        script = (ROOT / generate_project.SHARED_SCRIPT).read_text(encoding="utf-8")
        require("ExtensionPreprocessingJS" in script and "completionFunction" in script,
                "The shared Safari preprocessor is missing its native extension entry point.")
        with (ROOT / "DylanDownloader/PrivacyInfo.xcprivacy").open("rb") as stream:
            privacy = plistlib.load(stream)
        require(privacy.get("NSPrivacyTracking") is False and privacy.get("NSPrivacyTrackingDomains") == [], "No developer tracking domains should be declared.")
        require(privacy.get("NSPrivacyCollectedDataTypes") == [], "This local app does not send collected data to its developer.")
        reasons = {entry["NSPrivacyAccessedAPIType"]: entry["NSPrivacyAccessedAPITypeReasons"] for entry in privacy["NSPrivacyAccessedAPITypes"]}
        require(reasons == {"NSPrivacyAccessedAPICategoryFileTimestamp": ["C617.1"], "NSPrivacyAccessedAPICategoryDiskSpace": ["E174.1"]}, "Privacy reasons must match the app-container metadata and low-storage checks.")
        icons = ROOT / "DylanDownloader/Assets.xcassets/AppIcon.appiconset"
        source_icon = ROOT / "resources/AppIcon-source.png"
        require(source_icon.is_file(), "The approved icon source is missing.")
        check_png(source_icon, 1024)
        require((icons / "Icon-1024.png").read_bytes() == source_icon.read_bytes(),
                "The marketing icon must match the approved artwork.")
        catalog = json.loads((icons / "Contents.json").read_text())
        for entry in catalog["images"]:
            width = int(entry["size"].split("x")[0]) * int(entry["scale"].rstrip("x"))
            check_png(icons / entry["filename"], width)
        check_native_icon(project)
        for relative in ("DylanDownloader/Assets.xcassets/AccentColor.colorset/Contents.json", "DylanDownloader/Assets.xcassets/LaunchBackground.colorset/Contents.json"):
            json.loads((ROOT / relative).read_text())
        print(f"Validated {len(sources)} production Swift references, app and Safari action targets, shared schemes, bundle metadata, shared JavaScript, privacy manifest, legacy icon dimensions/CRCs, native light/dark icon fills, transparent character pixels, Xcode icon resource membership, and color assets.")
        print("This is configuration validation. Apple SDK type-checking and iPhone execution require macOS/Xcode.")
        return 0
    except (OSError, ValueError, KeyError, struct.error, ET.ParseError, zlib.error) as error:
        print("Validation failed: " + str(error), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
