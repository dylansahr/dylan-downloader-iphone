#!/usr/bin/env python3
"""Check the AltStore IPA, its ad-hoc capabilities, and bundled resources."""
import argparse
import json
from pathlib import Path, PurePosixPath
import plistlib
import stat
import struct
import sys
import zipfile

from generate_project import BUILD, VERSION

ROOT = Path(__file__).resolve().parent.parent
APP_PREFIX = "Payload/DylanDownloader.app/"
EXTENSION_PREFIX = APP_PREFIX + "PlugIns/DylanDownloaderSafari.appex/"
CAPTURE_PREFIX = APP_PREFIX + "PlugIns/KimikoCapture.appex/"
CODEC_PREFIX = APP_PREFIX + "Frameworks/KimikoAudioCodecs.framework/"
SHARE_GROUP = {"com.apple.security.application-groups": ["group.app.dylan.downloader.share-downloads"]}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def validate_ad_hoc_signature(executable, entitlements):
    """Verify the Mach-O carries only the entitlements AltStore needs to provision."""
    require(len(executable) >= 32, "Missing executable header")
    command_count, command_size = struct.unpack_from("<II", executable, 16)
    require(command_count <= 4096 and 32 + command_size <= len(executable), "Invalid Mach-O command bounds")
    offset = 32
    location = None
    for _ in range(command_count):
        require(offset + 8 <= 32 + command_size, "Truncated Mach-O command")
        command, size = struct.unpack_from("<II", executable, offset)
        require(size >= 8 and offset + size <= 32 + command_size, "Invalid Mach-O command")
        if command == 0x1D:
            require(location is None and size == 16, "Invalid code-signature command")
            location = struct.unpack_from("<II", executable, offset + 8)
        offset += size
    require(location is not None, "An ad-hoc signature is required for AltStore")
    start, length = location
    signature = executable[start:start + length]
    require(len(signature) == length and length >= 12, "Missing code-signature data")
    magic, used, count = struct.unpack_from(">III", signature)
    require(magic == 0xFADE0CC0 and 12 + count * 8 <= used <= length, "Invalid embedded code signature")
    slots = {}
    for index in range(count):
        slot, position = struct.unpack_from(">II", signature, 12 + index * 8)
        require(slot not in slots and 12 + count * 8 <= position <= used - 8, "Invalid code-signature slot")
        tag, size = struct.unpack_from(">II", signature, position)
        require(size >= 8 and position + size <= used, "Invalid code-signature blob")
        slots[slot] = (tag, signature[position + 8:position + size])
    code_tag, directory = slots.get(0, (0, b""))
    require(code_tag == 0xFADE0C02 and len(directory) >= 8
            and struct.unpack_from(">I", directory, 4)[0] & 0x2, "Expected ad-hoc code signing")
    require(not slots.get(0x10000, (0, b""))[1], "A certificate signature must not be packaged")
    if entitlements:
        tag, declared = slots.get(5, (0, b""))
        require(tag == 0xFADE7171 and plistlib.loads(declared) == entitlements,
                "The app-group entitlement differs from the reviewed declaration")
        require(slots.get(7, (0, b""))[0] == 0xFADE7172, "The app group needs DER entitlements")
    else:
        require(5 not in slots and 7 not in slots, "Unexpected nested bundle entitlements")


def validate_bundle(archive, prefix, identifier, executable, package_type, helper=False):
    info = plistlib.loads(archive.read(prefix + "Info.plist"))
    for key in ("CFBundleName", "CFBundleDisplayName"):
        value = info.get(key)
        require(isinstance(value, str) and bool(value.strip())
                and all(0x20 <= ord(character) <= 0x7e for character in value),
                "AltStore-compatible bundle names must use printable ASCII: " + prefix + key)
    require(info.get("CFBundleIdentifier") == identifier, "Unexpected bundle identifier: " + prefix)
    require(info.get("CFBundleExecutable") == executable and info.get("CFBundlePackageType") == package_type,
            "Unexpected executable or bundle type: " + prefix)
    require(info.get("CFBundleShortVersionString") == VERSION and info.get("CFBundleVersion") == BUILD,
            "Unexpected bundle version/build: " + prefix)
    require(info.get("CFBundleSupportedPlatforms") == ["iPhoneOS"], "The bundle is not an iPhone device build: " + prefix)
    require(info.get("UIDeviceFamily") == [1], "Expected an iPhone bundle: " + prefix)
    require(info.get("MinimumOSVersion") == ("18.0" if helper else "17.0"), "Unexpected minimum iOS version: " + prefix)
    add_purpose = info.get("NSPhotoLibraryAddUsageDescription")
    require(helper or (isinstance(add_purpose, str) and bool(add_purpose.strip()) and len(add_purpose.encode("utf-8")) <= 2048),
            "An add-only Photos purpose string is required: " + prefix)
    require("NSPhotoLibraryUsageDescription" not in info,
            "A release bundle must not contain the test host's Photos read-access purpose string: " + prefix)
    require("DylanPhotosFixture" not in info,
            "A release bundle must not contain simulator fixture identity markers: " + prefix)
    with archive.open(prefix + executable) as stream:
        header = stream.read(32)
    require(len(header) == 32 and struct.unpack("<II", header[:8]) == (0xfeedfacf, 0x0100000c),
            "The executable is not a thin arm64 Mach-O binary: " + prefix)
    require(struct.unpack("<I", header[12:16])[0] == 2, "Expected a Mach-O executable: " + prefix)
    return info


def validate(path):
    with zipfile.ZipFile(path) as archive:
        entries = archive.namelist()
        require(len(entries) == len(set(entries)), "Duplicate ZIP entries")
        for entry in archive.infolist():
            name = entry.filename
            part = PurePosixPath(name)
            require(not part.is_absolute() and not {".", ".."}.intersection(name.split("/")) and "\\" not in name,
                    "Unsafe archive path")
            require(name == "Payload/" or name.startswith(APP_PREFIX), "IPA must contain only the expected app in Payload/")
            require(not stat.S_ISLNK(entry.external_attr >> 16), "Symlinks are not allowed in this IPA")
            require(not name.endswith(("embedded.mobileprovision", "embedded.provisionprofile")),
                    "An account provisioning profile must not be packaged")
            if "/_CodeSignature/" in name:
                allowed = {bundle + "_CodeSignature/" + suffix
                           for bundle in (APP_PREFIX, EXTENSION_PREFIX, CAPTURE_PREFIX, CODEC_PREFIX)
                           for suffix in ("", "CodeResources")}
                require(name in allowed, "Unexpected signing resource")
            require(not any(component.endswith(".xctest") for component in part.parts), "Test bundles must not be packaged in the release IPA")
            for index, component in enumerate(part.parts):
                if component.endswith(".appex"):
                    require(index == 3 and component in ["DylanDownloaderSafari.appex", "KimikoCapture.appex"] and name.startswith((EXTENSION_PREFIX, CAPTURE_PREFIX)),
                            "Unexpected embedded extension")
                if component.endswith(".app"):
                    require(index == 1 and component == "DylanDownloader.app", "Unexpected nested app bundle")
            if name.startswith(APP_PREFIX + "PlugIns/") and name != APP_PREFIX + "PlugIns/":
                require(name.startswith((EXTENSION_PREFIX, CAPTURE_PREFIX)), "Unexpected item in PlugIns/")

        info = validate_bundle(archive, APP_PREFIX, "app.dylan.downloader", "DylanDownloader", "APPL")
        validate_ad_hoc_signature(archive.read(APP_PREFIX + "DylanDownloader"), SHARE_GROUP)
        require(archive.read(APP_PREFIX + "en.lproj/InfoPlist.strings") == (ROOT / "DylanDownloader/en.lproj/InfoPlist.strings").read_bytes(), "The localized visible name must be packaged unchanged")
        require(info.get("CFBundleName") == "Kimiko's Downloader" and info.get("CFBundleDisplayName") == "Kimiko's  Downloader", "The installed app name must include its space")
        require(info.get("UIFileSharingEnabled") is False and info.get("LSSupportsOpeningDocumentsInPlace") is False,
                "Photos-only Dylan must not expose an app Documents folder in Files")
        bundle_identifier = info["CFBundleIdentifier"]
        require(info.get("UIBackgroundModes") == ["processing"] and
                info.get("BGTaskSchedulerPermittedIdentifiers") == [
                    bundle_identifier + ".finish-downloads", bundle_identifier + ".*"
                ], "The packaged app must declare its Photos processing task")
        extension_info = validate_bundle(archive, EXTENSION_PREFIX, "app.dylan.downloader.safari-action", "DylanDownloaderSafari", "XPC!")
        validate_ad_hoc_signature(archive.read(EXTENSION_PREFIX + "DylanDownloaderSafari"), SHARE_GROUP)
        codecs = CODEC_PREFIX
        codec_info = plistlib.loads(archive.read(codecs + "Info.plist"))
        require(codec_info.get("CFBundleIdentifier") == "app.dylan.downloader.audio-codecs"
                and codec_info.get("CFBundleSupportedPlatforms") == ["iPhoneOS"],
                "Missing iPhone audio conversion framework")
        with archive.open(codecs + "KimikoAudioCodecs") as binary:
            header = binary.read(32)
        require(len(header) == 32 and struct.unpack("<II", header[:8]) == (0xfeedfacf, 0x0100000c)
                and struct.unpack("<I", header[12:16])[0] == 6, "Expected a thin arm64 audio dynamic library")
        validate_ad_hoc_signature(archive.read(codecs + "KimikoAudioCodecs"), {})
        require(b"LAME" in archive.read(codecs + "LICENSES.txt"), "Audio codec licenses are missing")
        require(extension_info.get("CFBundleDisplayName") == "Save with Kimiko", "Unexpected Safari action name")
        require(archive.read(EXTENSION_PREFIX + "KimikoCapture.js") == archive.read(CAPTURE_PREFIX + "KimikoCapture.js"),
                "The owned X browser must use the same reviewed stream observer as the Safari helper")
        extension = extension_info.get("NSExtension", {})
        require(extension.get("NSExtensionPointIdentifier") == "com.apple.share-services", "Incorrect browser Share extension point")
        require(not any(key in extension_info for key in ("CFBundleIconFile", "CFBundleIconFiles", "CFBundleIcons", "CFBundleSymbolName")),
                "The Share extension must inherit the containing app's reviewed Kimiko icon without an override")
        require(extension.get("NSExtensionPrincipalClass") == "DylanDownloaderSafari.ActionViewController", "Incorrect Safari Action principal class")
        attributes = extension.get("NSExtensionAttributes", {})
        require(attributes.get("NSExtensionJavaScriptPreprocessingFile") == "SafariMedia", "Incorrect Safari preprocessor filename")
        activation = attributes.get("NSExtensionActivationRule", {})
        require(isinstance(activation, dict)
                and activation.get("NSExtensionActivationDictionaryVersion") == 2
                and activation.get("NSExtensionActivationUsesStrictMatching") is False
                and activation.get("NSExtensionActivationSupportsWebPageWithMaxCount") == 1
                and activation.get("NSExtensionActivationSupportsText") is True
                and set(activation) == {
                    "NSExtensionActivationDictionaryVersion", "NSExtensionActivationUsesStrictMatching",
                    "NSExtensionActivationSupportsWebPageWithMaxCount", "NSExtensionActivationSupportsWebURLWithMaxCount",
                    "NSExtensionActivationSupportsText", "NSExtensionActivationSupportsMovieWithMaxCount",
                    "NSExtensionActivationSupportsImageWithMaxCount"
                }
                and activation.get("NSExtensionActivationSupportsWebURLWithMaxCount") == 1
                and activation.get("NSExtensionActivationSupportsImageWithMaxCount") == 1
                and activation.get("NSExtensionActivationSupportsMovieWithMaxCount") == 1,
                "Share action must use fuzzy version-2 matching for one webpage, web URL, or bounded text link, including mixed representations")
        require(APP_PREFIX + "Assets.car" in entries, "Compiled app asset catalog is missing")
        primary_icon = info.get("CFBundleIcons", {}).get("CFBundlePrimaryIcon", {})
        require(primary_icon.get("CFBundleIconName") == "AppIcon"
                and primary_icon.get("CFBundleIconFiles") == ["AppIcon60x60"],
                "The app must select the reviewed AppIcon: " + repr(primary_icon))
        require(APP_PREFIX + "AppIcon60x60@2x.png" in entries, "Compiled primary app icon is missing")
        expected_script = (ROOT / "DylanDownloader/Resources/SafariMedia.js").read_bytes()
        expected_privacy = plistlib.loads((ROOT / "DylanDownloader/PrivacyInfo.xcprivacy").read_bytes())
        for prefix in (APP_PREFIX, EXTENSION_PREFIX):
            require(archive.read(prefix + "SafariMedia.js") == expected_script, "Packaged JavaScript does not match the reviewed source: " + prefix)
            require(plistlib.loads(archive.read(prefix + "PrivacyInfo.xcprivacy")) == expected_privacy,
                    "Packaged privacy manifest does not match the reviewed source: " + prefix)
        helper = validate_bundle(archive, CAPTURE_PREFIX, "app.dylan.downloader.video-helper", "KimikoCapture", "XPC!", helper=True)
        validate_ad_hoc_signature(archive.read(CAPTURE_PREFIX + "KimikoCapture"), {})
        require(helper.get("CFBundleDisplayName") == "Kimiko Video Helper", "Incorrect Safari helper name")
        require(helper.get("NSExtension", {}).get("NSExtensionPointIdentifier") == "com.apple.Safari.web-extension", "Incorrect Safari web extension point")
        require(helper.get("NSExtension", {}).get("NSExtensionPrincipalClass") == "KimikoCapture.SafariWebExtensionHandler", "Incorrect Safari helper principal class")
        for name in ["KimikoCapture.js", "manifest.json", "popup.html"]:
            require(archive.read(CAPTURE_PREFIX + name) == (ROOT / "KimikoCapture/Resources" / name).read_bytes(), "Safari helper resource mismatch: " + name)
        require(archive.read(APP_PREFIX + "KimikoCapture.js") == (ROOT / "KimikoCapture/Resources/KimikoCapture.js").read_bytes(), "Tested helper script differs from packaged extension")
        require(plistlib.loads(archive.read(CAPTURE_PREFIX + "PrivacyInfo.xcprivacy")) == expected_privacy, "Safari helper privacy mismatch")
        require(archive.testzip() is None, "IPA ZIP checksum verification failed")
        return info


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ipa")
    args = parser.parse_args()
    try:
        info = validate(args.ipa)
        print(f"Validated AltStore IPA: {info['CFBundleIdentifier']} {info['CFBundleShortVersionString']} build {info['CFBundleVersion']}, including both extensions and the shared download entitlement.")
        return 0
    except (OSError, ValueError, KeyError, struct.error, plistlib.InvalidFileException, zipfile.BadZipFile) as error:
        print("IPA validation failed: " + str(error), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
