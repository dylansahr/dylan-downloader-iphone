#!/usr/bin/env python3
"""Validate portable project metadata without pretending to compile iOS code."""
import json
from pathlib import Path
import plistlib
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


def check_png(path, expected):
    data = path.read_bytes()
    require(data[:8] == b"\x89PNG\r\n\x1a\n", "Invalid PNG: " + str(path))
    position, compressed = 8, bytearray()
    header = None
    while position < len(data):
        length = struct.unpack(">I", data[position:position + 4])[0]
        tag = data[position + 4:position + 8]
        content = data[position + 8:position + 8 + length]
        checksum = struct.unpack(">I", data[position + 8 + length:position + 12 + length])[0]
        require(zlib.crc32(tag + content) & 0xffffffff == checksum, "PNG checksum mismatch: " + str(path))
        if tag == b"IHDR":
            header = struct.unpack(">IIBBBBB", content)
        elif tag == b"IDAT":
            compressed.extend(content)
        elif tag == b"IEND":
            break
        position += length + 12
    require(header == (expected, expected, 8, 2, 0, 0, 0), "App icons must be opaque RGB PNGs with the specified dimensions: " + str(path))
    require(len(zlib.decompress(compressed)) == expected * (expected * 3 + 1), "Incomplete PNG pixels: " + str(path))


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
        require(extension.get("NSExtensionPointIdentifier") == "com.apple.ui-services", "The Safari action uses the wrong extension point.")
        require(extension.get("NSExtensionPrincipalClass") == "$(PRODUCT_MODULE_NAME).ActionViewController",
                "The Safari action principal class is incorrect.")
        require("NSExtensionMainStoryboard" not in extension, "The Safari action uses its reviewed programmatic controller.")
        attributes = extension.get("NSExtensionAttributes", {})
        require(attributes.get("NSExtensionJavaScriptPreprocessingFile") == "SafariMedia", "The Safari preprocessor resource is incorrect.")
        activation = attributes.get("NSExtensionActivationRule", {})
        require(isinstance(activation, dict)
                and activation.get("NSExtensionActivationSupportsWebPageWithMaxCount") == 1
                and set(activation) == {"NSExtensionActivationSupportsWebPageWithMaxCount", "NSExtensionActivationSupportsWebURLWithMaxCount"}
                and activation.get("NSExtensionActivationSupportsWebURLWithMaxCount") == 1,
                "The browser action must explicitly support one webpage and one web URL.")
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
        for relative in ("DylanDownloader/Assets.xcassets/AccentColor.colorset/Contents.json", "DylanDownloader/Assets.xcassets/LaunchBackground.colorset/Contents.json"):
            json.loads((ROOT / relative).read_text())
        print(f"Validated {len(sources)} production Swift references, app and Safari action targets, shared schemes, bundle metadata, shared JavaScript, privacy manifest, icon dimensions/CRCs, and color assets.")
        print("This is configuration validation. Apple SDK type-checking and iPhone execution require macOS/Xcode.")
        return 0
    except (OSError, ValueError, KeyError, struct.error, ET.ParseError, zlib.error) as error:
        print("Validation failed: " + str(error), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
