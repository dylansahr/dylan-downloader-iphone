#!/usr/bin/env python3
"""Record reproducibility information next to a successfully checked IPA."""
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys

sys.dont_write_bytecode = True
import inspect_ipa


def output(*args):
    return subprocess.check_output(args, text=True).strip()


def main():
    ipa = Path(sys.argv[1]).resolve()
    root = Path(__file__).resolve().parent.parent
    info = inspect_ipa.validate(ipa)
    digest = hashlib.sha256(ipa.read_bytes()).hexdigest()
    production_sources = sorted(
        list((root / "DylanDownloader").rglob("*.swift"))
        + list((root / "DylanDownloaderSafari").glob("*.swift"))
        + list((root / "DylanDownloader/Resources").glob("*.js"))
    )
    icon_directory = root / "DylanDownloader/Assets.xcassets/AppIcon.appiconset"
    native_icon_directory = root / "DylanDownloader/AppIcon.icon"
    icon_assets = sorted(list(icon_directory.glob("*.png"))
                         + [icon_directory / "Contents.json", root / "resources/AppIcon-source.png",
                            root / "resources/AppIcon-foreground.png", native_icon_directory / "icon.json"]
                         + [p for p in (native_icon_directory / "Assets").rglob("*") if p.is_file()])
    record = {
        "app": "Dylan Downloader", "version": info["CFBundleShortVersionString"],
        "build": info["CFBundleVersion"], "signed": False,
        "embeddedAction": {"name": "Save with Dylan", "bundleIdentifier": "app.dylan.downloader.safari-action",
                           "version": info["CFBundleShortVersionString"], "build": info["CFBundleVersion"]},
        "createdUTC": datetime.now(timezone.utc).isoformat(),
        "artifact": ipa.name, "sha256": digest,
        "sourceCommit": os.environ.get("GITHUB_SHA") or None,
        "xcode": output("xcodebuild", "-version"),
        "swift": output("xcrun", "swift", "--version"),
        "iPhoneSDK": output("xcrun", "--sdk", "iphoneos", "--show-sdk-version"),
        "checksPassed": ["project metadata", "portable core tests", "iOS simulator app and Action extension compile", "unsigned iOS device app and Action extension compile", "IPA structural validation", "embedded Action extension and matching shared JavaScript/privacy resources", "compiled primary app icon and catalog metadata"],
        "checksNotPerformed": ["physical iPhone runtime behavior", "physical iPhone Home Screen Automatic dark-mode switching and Clear appearance", "personal signing and installation with the extension retained", "Chrome and Safari Share-menu activation on the user's iPhone", "Chrome and Safari media download and Files export on the user's iPhone", "Chrome delivery of webpage preprocessing results", "X account sign-in success in the embedded browser", "live Instagram Reel download"],
        "sourceSHA256": {p.relative_to(root).as_posix(): hashlib.sha256(p.read_bytes()).hexdigest()
                         for p in production_sources},
        "iconSHA256": {p.relative_to(root).as_posix(): hashlib.sha256(p.read_bytes()).hexdigest()
                       for p in icon_assets},
    }
    # The workflow sets this only after the separate real simulator test gate
    # exits successfully. Local packaging alone must not claim runtime tests.
    if os.environ.get("DYLAN_BROWSER_RUNTIME_PASSED") == "1":
        record["checksPassed"].extend(["iOS simulator browser runtime tests", "native shared-item input, cancellation and video-selection fixture tests", "live X post page commit and nonblank content in the iOS simulator"])
        hls_report = json.loads((root / "build/BrowserRuntime/hls-vod-passthrough.json").read_text())
        if (hls_report.get("fixtureOnly") is not True
                or hls_report.get("videoSamplesUnchanged") is not True
                or hls_report.get("highestAdvertisedVariantSelected") is not True
                or hls_report.get("allRequestsCredentialFree") is not True
                or hls_report.get("videoTracks") != 1 or hls_report.get("audioTracks") != 1
                or not hls_report.get("inputVideoSamples")
                or hls_report.get("inputVideoSamples") != hls_report.get("outputVideoSamples")
                or hls_report.get("inputVideoSampleSHA256") != hls_report.get("outputVideoSampleSHA256")):
            raise ValueError("The native HLS passthrough fixture evidence is missing or invalid.")
        record["hlsPassthroughFixture"] = hls_report
        record["checksPassed"].append("native HLS VOD assembly with separate audio and compressed-video sample preservation")
    evidence = root / "build/icon-previews"
    compiled_icon = json.loads((evidence / "compiled-icon-record.json").read_text())
    if compiled_icon.get("status") != "passed":
        raise ValueError("A successful compiled native-icon check is required.")
    record["compiledIcon"] = compiled_icon
    record["checksPassed"].append("compiled native AppIcon stack and dark rendition")
    preview_path = evidence / "icon-preview-record.json"
    if preview_path.is_file():
        previews = json.loads(preview_path.read_text())
        expected = {p.relative_to(native_icon_directory).as_posix(): hashlib.sha256(p.read_bytes()).hexdigest()
                    for p in native_icon_directory.rglob("*") if p.is_file()}
        if previews.get("status") != "passed" or previews.get("sourceSHA256") != expected:
            raise ValueError("The native icon previews are incomplete or stale.")
        record["nativeIconPreviews"] = previews
        record["checksPassed"].append("six native iOS icon appearance renders")
    (ipa.parent / "build-record.json").write_text(json.dumps(record, indent=2) + "\n")
    (ipa.parent / "SHA256SUMS").write_text(digest + "  " + ipa.name + "\n")
    print("Saved build-record.json and SHA256SUMS beside the IPA.")


if __name__ == "__main__":
    main()
