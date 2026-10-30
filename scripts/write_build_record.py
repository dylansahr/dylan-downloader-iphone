#!/usr/bin/env python3
"""Record reproducibility information next to a successfully checked IPA."""
from datetime import datetime, timezone
import hashlib
import json
import math
import os
from pathlib import Path
import re
import subprocess
import sys

sys.dont_write_bytecode = True
import inspect_ipa


def output(*args):
    return subprocess.check_output(args, text=True).strip()



def fixture_report(directory, label):
    path = directory / (label + ".json")
    if path.stat().st_size > 64 * 1024:
        raise ValueError("Oversized native fixture report: " + label)
    report = json.loads(path.read_text())
    if not isinstance(report, dict) or report.get("fixtureOnly") is not True:
        raise ValueError("Missing or invalid native fixture report: " + label)
    return report


def require_fields(report, expected, label):
    for key, value in expected.items():
        actual = report.get(key)
        if type(actual) is not type(value) or actual != value:
            raise ValueError("Invalid native fixture evidence: " + label + "." + key)


def finite_number(value):
    return type(value) in (int, float) and math.isfinite(value)


def release_fixture_evidence(directory):
    """Keep executed fixture evidence beside the exact IPA, without device claims."""
    expected = {
        "share-action-configuration": {
            "embeddedActionPresent": True, "dictionaryVersion": 2,
            "extensionPoint": "com.apple.share-services", "iconSource": "containing-app",
            "appIconName": "AppIcon", "strictMatching": True, "webPageMaxCount": 1,
            "webURLMaxCount": 1, "preprocessingResourcesMatch": True,
            "physicalShareSheetVisibilityTested": False,
        },
        "shared-mixed-representations": {"signedURLPreserved": True, "unusedPreviewsRequested": False},
        "shared-page-with-previews": {"pagePreferred": True, "candidateCount": 1, "unusedAttachmentsRequested": False},
        "shared-previews-rejected": {"rejectedCases": 3},
        "x-source-precedence": {"cases": 2, "signedQueryPreserved": True},
        "x-lazy-player": {"cases": 2, "quotedPlayersExcluded": True, "passwordExcluded": True},
        "x-post-ownership": {"cases": 5, "hiddenDuplicateHandled": True},
        "x-delayed-source": {"candidateCount": 1, "completionCount": 1},
        "x-bounded-retry": {"cases": 2, "navigationKeptOriginalPost": True},
        "safari-discovery-recovery": {
            "streamCandidatePreserved": True, "failedLookupDidNotErasePlayer": True, "observedPlayers": 1,
        },
        "safari-extension-installation": {
            "missingIncludedAndIncompleteDistinguished": True, "enabledShareDestinationsInspected": False,
        },
        "photos-save-ui-state": {
            "duplicateTapsSuppressed": True, "successRemembered": True, "photoLibraryAccessed": False,
        },
        "generic-quality-choices": {
            "candidateCount": 5, "videoCount": 4, "knownResolutions": [1080, 720, 480],
            "mergedFPS": 60, "layoutDimensionsIgnored": True, "signedQueryPreserved": True,
        },
    }
    reports = {label: fixture_report(directory, label) for label in expected}
    for label, fields in expected.items():
        require_fields(reports[label], fields, label)
    representations = reports["shared-mixed-representations"].get("representations")
    if type(representations) is not int or representations < 2:
        raise ValueError("The mixed-representation Share fixture did not exercise preview types.")

    photos = {kind: fixture_report(directory, label) for kind, label in {
        "gif": "photos-gif-original", "video": "photos-video-original", "policy": "photos-save-policy"
    }.items()}
    for kind in ("gif", "video"):
        report = photos[kind]
        require_fields(report, {"originalBytesPreserved": True, "originalFilenamePreserved": True,
                                "sourceStillExists": True}, "photos-" + kind + "-original")
        if type(report.get("bytes")) is not int or report["bytes"] <= 0:
            raise ValueError("The Photos fixture is missing its original resource byte count: " + kind)
        if not isinstance(report.get("sha256"), str) or re.fullmatch(r"[0-9a-f]{64}", report["sha256"]) is None:
            raise ValueError("The Photos fixture is missing a valid original resource digest: " + kind)
    require_fields(photos["gif"], {
        "bytes": 219, "sha256": "56f088fc1fec64d945f9098741ab7889e06dcdedff4c95da2e5c132ff7c3da22", "frames": 3
    }, "photos-gif-original")
    delays = photos["gif"].get("frameDelays")
    if (not isinstance(delays, list) or len(delays) != 3
            or not all(finite_number(actual) and abs(actual - expected) < 0.000001
                       for actual, expected in zip(delays, (0.1, 0.2, 0.3)))):
        raise ValueError("The Photos GIF fixture did not retain its frame delays.")
    require_fields(photos["video"], {"width": 160, "height": 90}, "photos-video-original")
    duration = photos["video"].get("duration")
    if not finite_number(duration) or abs(duration - 2) > 0.12:
        raise ValueError("The Photos MP4 fixture did not retain its complete duration.")
    require_fields(photos["policy"], {"remoteImportRejected": True, "cancelledBeforeCommit": True},
                   "photos-save-policy")

    driver = json.loads((directory / "driver-summary.json").read_text())
    require_fields(driver, {"xcodebuildExitCode": 0, "driverExitCode": 0, "missingReports": []},
                   "browser-runtime-driver")
    if driver.get("scheme") not in ("BrowserRuntimeTests", "BrowserRuntimeDiagnostics"):
        raise ValueError("The runtime driver did not identify an approved test scheme.")
    labels = {report.get("label") for report in driver.get("reports", []) if isinstance(report, dict)}
    required = set(expected) | {"photos-gif-original", "photos-video-original", "photos-save-policy", "hls-vod-passthrough"}
    if not required.issubset(labels):
        raise ValueError("The successful native driver is missing required release fixtures.")
    return photos, reports, driver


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
                           "version": info["CFBundleShortVersionString"], "build": info["CFBundleVersion"],
                           "extensionPoint": "com.apple.share-services", "iconSource": "containing-app"},
        "photoLibraryPrivacyDeclarations": {"appAndExtensionHaveAddPurpose": True, "readPurposePresent": False},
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
        record["checksPassed"].extend(["iOS simulator browser runtime tests", "native shared-item input, cancellation and video-selection fixture tests"])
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
        photos, discovery, driver = release_fixture_evidence(root / "build/BrowserRuntime")
        record["photosOriginalResourceFixtures"] = photos
        record["shareDiscoveryFixtures"] = discovery
        record["browserRuntimeDriver"] = driver
        if driver["scheme"] == "BrowserRuntimeDiagnostics":
            record["checksPassed"].append("live X post page commit and nonblank content in the iOS simulator")
        record["checksPassed"].extend([
            "native Photos original GIF and MP4 resource byte and filename roundtrips",
            "native Photos pre-commit cancellation and duplicate-save UI state",
            "version-2 Share extension metadata and mixed webpage/URL representation fixtures",
            "exact-post lazy-player detection, HLS source preference and bounded source hydration",
            "discovery recovery preserves observed player and stream state",
            "generic quality choices retain source-reported resolution, FPS and signed URLs",
            "release app and Share extension declare add-only Photos access without a read-purpose string",
        ])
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
