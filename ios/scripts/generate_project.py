#!/usr/bin/env python3
"""Create the standard Xcode project without XcodeGen or other dependencies.

App source discovery uses DylanDownloader/*.swift (recursively) and one explicit
simulator-only Photos permission fixture from RuntimeSupport.
The browser Action extension includes its own sources and an explicit safe core.
RuntimeTests/*.swift belongs only to the optional hosted simulator test target.
PermissionUITests has a separate UI test target for disposable simulator setup.
Stable object identifiers keep generated changes small and reviewable.
"""

import argparse
import hashlib
import json
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parent.parent
APP = ROOT / "DylanDownloader"
EXTENSION = ROOT / "DylanDownloaderSafari"
PROJECT = ROOT / "DylanDownloader.xcodeproj"
VERSION = "0.1.75"
BUILD = "75"
SHARED_SCRIPT = "DylanDownloader/Resources/SafariMedia.js"
CAPTURE_SCRIPT = "KimikoCapture/Resources/KimikoCapture.js"
CAPTURE_MANIFEST = "KimikoCapture/Resources/manifest.json"
CAPTURE_SOURCES = ["KimikoCapture/SafariWebExtensionHandler.swift"]
CAPTURE_RESOURCES = [CAPTURE_SCRIPT, CAPTURE_MANIFEST, "KimikoCapture/Resources/popup.html", "DylanDownloader/PrivacyInfo.xcprivacy"]
RUNTIME_SUPPORT_SOURCES = ["RuntimeSupport/PhotosPermissionFixture.swift"]
PERMISSION_UI_SOURCES = ["PermissionUITests/PhotosPermissionUITests.swift"]
AUDIO_FRAMEWORK = "build/audio-codecs/KimikoAudioCodecs.xcframework"
SHARE_DOWNLOAD_ENTITLEMENTS = "DylanDownloader/ShareDownloads.entitlements"
EXTENSION_CORE_SOURCES = [
    "DylanDownloader/Core/AudioExport.swift",
    "DylanDownloader/Core/SoundCloudTrack.swift",
    "DylanDownloader/UI/AudioExportViewController.swift",
    "DylanDownloader/UI/SoundCloudDownloadViewController.swift",
    "DylanDownloader/Core/ArtworkPageScanner.swift",
    "DylanDownloader/Core/PixivPostDiscovery.swift",
    "DylanDownloader/Core/JoyReactorPostDiscovery.swift",
    "DylanDownloader/Core/Rule34PostDiscovery.swift",
    "DylanDownloader/Core/PixivAnimationDownload.swift",
    "DylanDownloader/Core/UgoiraGIFConverter.swift",
    "DylanDownloader/Core/UgoiraZIPArchive.swift",
    "DylanDownloader/Core/FacebookPostDiscovery.swift",
    "DylanDownloader/Core/InstagramPostDiscovery.swift",
    "DylanDownloader/Core/InstagramMusicExport.swift",
    "DylanDownloader/Core/GIFFrameWriter.swift",
    "DylanDownloader/Core/MediaExperience.swift",
    "DylanDownloader/Core/DiagnosticsJournal.swift",
    "DylanDownloader/Core/Models.swift",
    "DylanDownloader/Core/MediaDiscovery.swift",
    "DylanDownloader/Core/XPostDiscovery.swift",
    "DylanDownloader/Core/XPostExport.swift",
    "DylanDownloader/Core/YouTubeDiscovery.swift",
    "DylanDownloader/Core/TikTokVideoDiscovery.swift",
    "DylanDownloader/Core/RedditPostDiscovery.swift",
    "DylanDownloader/Core/RedditDASHVideo.swift",
    "DylanDownloader/Core/DownloadStorage.swift",
    "DylanDownloader/Core/DownloadSessionDelegate.swift",
    "DylanDownloader/Core/ShareBackgroundDownloads.swift",
    "DylanDownloader/Core/PageMediaDiscovery.swift",
    "DylanDownloader/Core/SharedLinkDiscovery.swift",
    "DylanDownloader/Core/SharedBrowserInput.swift",
    "DylanDownloader/Core/SafariPageRecovery.swift",
    "DylanDownloader/Core/MediaQuality.swift",
    "DylanDownloader/Core/MediaFileSize.swift",
    "DylanDownloader/Core/PhotoLibrarySaver.swift",
    "DylanDownloader/Core/XGIFConverter.swift",
    "DylanDownloader/Core/VideoMetadata.swift",
    "DylanDownloader/Core/HLSPlaylist.swift",
    "DylanDownloader/Core/HLSVideoDownload.swift",
]


def identifier(value):
    return hashlib.sha256(value.encode("utf-8")).hexdigest()[:24].upper()


def serialize(value, depth=0, references=None):
    """Write conventional OpenStep syntax understood by Xcode and EAS.

    Section and reference comments have no effect on the Xcode project data,
    but the Node xcode reader uses them to group objects and resolve arrays.
    Keep numeric strings, paths and build expressions quoted as before.
    """
    if references is None:
        objects = value.get("objects", {}) if isinstance(value, dict) else {}
        references = {}
        for uid, item in objects.items():
            named = objects.get(item.get("fileRef"), item)
            comment = str(named.get("name") or named.get("path") or item["isa"])
            comment = comment.replace("/*", "").replace("*/", "").replace("\n", " ").replace("\r", " ")
            references[uid] = comment

    def key_token(key):
        text = str(key)
        return text if re.fullmatch(r"[A-Za-z0-9_]+", text) else json.dumps(text)

    indent = "\t" * depth
    if isinstance(value, dict):
        rows = ["{"]
        for key, item in value.items():
            if depth == 0 and key == "objects":
                # Sections are comments, not extra dictionary levels.
                object_rows = ["{"]
                for section in sorted({obj["isa"] for obj in item.values()}):
                    object_rows.append(f"\t\t/* Begin {section} section */")
                    for uid, obj in item.items():
                        if obj["isa"] == section:
                            object_rows.append("\t\t" + uid + " /* " + references[uid] + " */ = " +
                                               serialize(obj, 2, references) + ";")
                    object_rows.append(f"\t\t/* End {section} section */")
                object_rows.append("\t}")
                serialized = "\n".join(object_rows)
            else:
                serialized = serialize(item, depth + 1, references)
            rows.append("\t" * (depth + 1) + key_token(key) + " = " + serialized + ";")
        return "\n".join(rows + [indent + "}"])
    if isinstance(value, list):
        if not value:
            return "()"
        rows = ["("] + ["\t" * (depth + 1) + serialize(item, depth + 1, references) + "," for item in value]
        return "\n".join(rows + [indent + ")"])
    if isinstance(value, int):
        return str(value)
    text = str(value)
    if text in references:
        return text + " /* " + references[text] + " */"
    if re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", text):
        return text
    return json.dumps(text, ensure_ascii=True)


def project_contents():
    sources = sorted([p.relative_to(ROOT).as_posix() for p in APP.rglob("*.swift")]
                     + RUNTIME_SUPPORT_SOURCES)
    extension_own_sources = sorted(p.relative_to(ROOT).as_posix() for p in EXTENSION.glob("*.swift"))
    required_extension_sources = {"DylanDownloaderSafari/ActionViewController.swift",
                                  "DylanDownloaderSafari/SafariDownloadTransfer.swift",
                                  "DylanDownloaderSafari/SharePostBrowserViewController.swift",
                                  "DylanDownloaderSafari/ShareArtworkBrowserViewController.swift"}
    if set(extension_own_sources) != required_extension_sources:
        raise ValueError("The Safari Action extension must contain its four reviewed Swift sources.")
    extension_sources = EXTENSION_CORE_SOURCES + extension_own_sources
    # Exercise the actual Share controller/transfer in the hosted simulator
    # tests. The conditional import applies only to the runtime test target.
    runtime_sources = sorted([p.relative_to(ROOT).as_posix() for p in (ROOT / "RuntimeTests").glob("*.swift")]
                             + extension_own_sources)
    if "RuntimeTests/BrowserRuntimeTests.swift" not in runtime_sources:
        raise ValueError("The optional runtime test source RuntimeTests/BrowserRuntimeTests.swift is missing.")
    if not sources or "DylanDownloader/DylanDownloaderApp.swift" not in sources:
        raise ValueError("The app entry point DylanDownloader/DylanDownloaderApp.swift is missing.")
    resources = ["DylanDownloader/Assets.xcassets", "DylanDownloader/AppIcon.icon", SHARED_SCRIPT]
    resources += [CAPTURE_SCRIPT, "DylanDownloader/en.lproj"]
    resources += sorted(p.relative_to(ROOT).as_posix() for p in APP.rglob("*.xcprivacy"))
    extension_resources = [SHARED_SCRIPT, CAPTURE_SCRIPT, "DylanDownloader/PrivacyInfo.xcprivacy"]
    plist_paths = ["DylanDownloader/Info.plist", "DylanDownloaderSafari/Info.plist"]
    for relative in plist_paths + resources + extension_sources + CAPTURE_SOURCES + CAPTURE_RESOURCES + ["KimikoCapture/Info.plist", SHARE_DOWNLOAD_ENTITLEMENTS] + RUNTIME_SUPPORT_SOURCES + PERMISSION_UI_SOURCES:
        if not (ROOT / relative).exists():
            raise ValueError("Missing required resource: " + relative)

    objects = {}

    def add(key, data):
        uid = identifier(key)
        if uid in objects:
            raise ValueError("Duplicate project object: " + key)
        objects[uid] = data
        return uid

    file_refs = {}
    for relative in sorted(set(sources + extension_own_sources + runtime_sources + PERMISSION_UI_SOURCES + plist_paths + resources + CAPTURE_SOURCES + CAPTURE_RESOURCES + ["KimikoCapture/Info.plist"])):
        kind = "sourcecode.swift" if relative.endswith(".swift") else "text.plist.xml"
        if relative.endswith(".xcassets"):
            kind = "folder.assetcatalog"
        elif relative.endswith(".icon"):
            kind = "folder.iconcomposer.icon"
        elif relative.endswith(".lproj"):
            kind = "folder"
        elif relative.endswith(".js"):
            kind = "sourcecode.javascript"
        elif relative.endswith(".json"):
            kind = "text.json"
        elif relative.endswith(".html"):
            kind = "text.html"
        file_refs[relative] = add("file:" + relative, {
            "isa": "PBXFileReference", "lastKnownFileType": kind,
            "name": Path(relative).name, "path": relative, "sourceTree": "SOURCE_ROOT",
        })
    app_product = add("product:app", {
        "isa": "PBXFileReference", "explicitFileType": "wrapper.application",
        "includeInIndex": 0, "path": "DylanDownloader.app", "sourceTree": "BUILT_PRODUCTS_DIR",
    })
    extension_product = add("product:safari-extension", {
        "isa": "PBXFileReference", "explicitFileType": "wrapper.app-extension",
        "includeInIndex": 0, "path": "DylanDownloaderSafari.appex", "sourceTree": "BUILT_PRODUCTS_DIR",
    })
    capture_product = add("product:capture-extension", {
        "isa": "PBXFileReference", "explicitFileType": "wrapper.app-extension",
        "includeInIndex": 0, "path": "KimikoCapture.appex", "sourceTree": "BUILT_PRODUCTS_DIR",
    })
    runtime_product = add("product:runtime-tests", {
        "isa": "PBXFileReference", "explicitFileType": "wrapper.cfbundle",
        "includeInIndex": 0, "path": "BrowserRuntimeTests.xctest", "sourceTree": "BUILT_PRODUCTS_DIR",
    })
    permission_ui_product = add("product:photos-permission-ui-tests", {
        "isa": "PBXFileReference", "explicitFileType": "wrapper.cfbundle",
        "includeInIndex": 0, "path": "PhotosPermissionUITests.xctest", "sourceTree": "BUILT_PRODUCTS_DIR",
    })

    def source_group(prefix):
        files = sorted(p for p in file_refs if str(Path(p).parent) == prefix)
        subdirs = sorted({p[len(prefix) + 1:].split("/")[0] for p in file_refs
                          if p.startswith(prefix + "/") and "/" in p[len(prefix) + 1:]})
        children = [source_group(prefix + "/" + child) for child in subdirs]
        children += [file_refs[p] for p in files]
        return add("group:" + prefix, {
            "isa": "PBXGroup", "children": children,
            "name": Path(prefix).name, "sourceTree": "<group>",
        })

    source_root = source_group("DylanDownloader")
    extension_group = source_group("DylanDownloaderSafari")
    capture_group = source_group("KimikoCapture")
    runtime_group = source_group("RuntimeTests")
    runtime_support_group = source_group("RuntimeSupport")
    permission_ui_group = source_group("PermissionUITests")
    products = add("group:products", {"isa": "PBXGroup", "children": [app_product, extension_product, capture_product, runtime_product, permission_ui_product], "name": "Products", "sourceTree": "<group>"})
    audio_framework_ref = add("file:" + AUDIO_FRAMEWORK, {"isa": "PBXFileReference", "lastKnownFileType": "wrapper.xcframework",
        "name": "KimikoAudioCodecs.xcframework", "path": AUDIO_FRAMEWORK, "sourceTree": "SOURCE_ROOT"})
    main_group = add("group:root", {"isa": "PBXGroup", "children": [source_root, extension_group, capture_group, runtime_group, runtime_support_group, permission_ui_group, audio_framework_ref, products], "sourceTree": "<group>"})
    source_builds = [add("build:" + p, {"isa": "PBXBuildFile", "fileRef": file_refs[p]}) for p in sources]
    resource_builds = [add("build:" + p, {"isa": "PBXBuildFile", "fileRef": file_refs[p]}) for p in resources]
    sources_phase = add("phase:sources", {"isa": "PBXSourcesBuildPhase", "buildActionMask": 2147483647, "files": source_builds, "runOnlyForDeploymentPostprocessing": 0})
    app_audio_link = add("build:audio-codecs", {"isa": "PBXBuildFile", "fileRef": audio_framework_ref})
    frameworks_phase = add("phase:frameworks", {"isa": "PBXFrameworksBuildPhase", "buildActionMask": 2147483647, "files": [app_audio_link], "runOnlyForDeploymentPostprocessing": 0})
    resources_phase = add("phase:resources", {"isa": "PBXResourcesBuildPhase", "buildActionMask": 2147483647, "files": resource_builds, "runOnlyForDeploymentPostprocessing": 0})
    extension_builds = [add("extension-build:" + p, {"isa": "PBXBuildFile", "fileRef": file_refs[p]}) for p in extension_sources]
    extension_resource_builds = [add("extension-build:" + p, {"isa": "PBXBuildFile", "fileRef": file_refs[p]}) for p in extension_resources]
    extension_sources_phase = add("phase:extension-sources", {"isa": "PBXSourcesBuildPhase", "buildActionMask": 2147483647, "files": extension_builds, "runOnlyForDeploymentPostprocessing": 0})
    extension_audio_link = add("extension-build:audio-codecs", {"isa": "PBXBuildFile", "fileRef": audio_framework_ref})
    extension_frameworks_phase = add("phase:extension-frameworks", {"isa": "PBXFrameworksBuildPhase", "buildActionMask": 2147483647, "files": [extension_audio_link], "runOnlyForDeploymentPostprocessing": 0})
    extension_resources_phase = add("phase:extension-resources", {"isa": "PBXResourcesBuildPhase", "buildActionMask": 2147483647, "files": extension_resource_builds, "runOnlyForDeploymentPostprocessing": 0})
    extension_embed = add("embed:safari-extension", {
        "isa": "PBXBuildFile", "fileRef": extension_product,
        "settings": {"ATTRIBUTES": ["CodeSignOnCopy", "RemoveHeadersOnCopy"]},
    })
    capture_source_builds = [add("capture-build:" + name, {"isa": "PBXBuildFile", "fileRef": file_refs[name]}) for name in CAPTURE_SOURCES]
    capture_resource_builds = [add("capture-build:" + name, {"isa": "PBXBuildFile", "fileRef": file_refs[name]}) for name in CAPTURE_RESOURCES]
    capture_sources_phase = add("phase:capture-sources", {"isa": "PBXSourcesBuildPhase", "buildActionMask": 2147483647, "files": capture_source_builds, "runOnlyForDeploymentPostprocessing": 0})
    capture_resources_phase = add("phase:capture-resources", {"isa": "PBXResourcesBuildPhase", "buildActionMask": 2147483647, "files": capture_resource_builds, "runOnlyForDeploymentPostprocessing": 0})
    capture_frameworks_phase = add("phase:capture-frameworks", {"isa": "PBXFrameworksBuildPhase", "buildActionMask": 2147483647, "files": [], "runOnlyForDeploymentPostprocessing": 0})
    capture_embed = add("embed:capture-extension", {"isa": "PBXBuildFile", "fileRef": capture_product, "settings": {"ATTRIBUTES": ["CodeSignOnCopy", "RemoveHeadersOnCopy"]}})
    extension_embed_phase = add("phase:embed-extensions", {
        "isa": "PBXCopyFilesBuildPhase", "buildActionMask": 2147483647,
        "dstPath": "", "dstSubfolderSpec": 13, "files": [extension_embed, capture_embed],
        "name": "Embed App Extensions", "runOnlyForDeploymentPostprocessing": 0,
    })
    audio_embed = add("embed:audio-codecs", {"isa": "PBXBuildFile", "fileRef": audio_framework_ref,
                                              "settings": {"ATTRIBUTES": ["CodeSignOnCopy", "RemoveHeadersOnCopy"]}})
    audio_embed_phase = add("phase:embed-audio", {
        "isa": "PBXCopyFilesBuildPhase", "buildActionMask": 2147483647, "dstPath": "",
        "dstSubfolderSpec": 10, "files": [audio_embed], "name": "Embed Audio Codecs", "runOnlyForDeploymentPostprocessing": 0,
    })
    runtime_builds = [add("build:" + p, {"isa": "PBXBuildFile", "fileRef": file_refs[p]}) for p in runtime_sources]
    runtime_sources_phase = add("phase:runtime-sources", {"isa": "PBXSourcesBuildPhase", "buildActionMask": 2147483647, "files": runtime_builds, "runOnlyForDeploymentPostprocessing": 0})
    runtime_audio_link = add("runtime-build:audio-codecs", {"isa": "PBXBuildFile", "fileRef": audio_framework_ref})
    runtime_frameworks_phase = add("phase:runtime-frameworks", {"isa": "PBXFrameworksBuildPhase", "buildActionMask": 2147483647, "files": [runtime_audio_link], "runOnlyForDeploymentPostprocessing": 0})
    runtime_resources_phase = add("phase:runtime-resources", {"isa": "PBXResourcesBuildPhase", "buildActionMask": 2147483647, "files": [], "runOnlyForDeploymentPostprocessing": 0})
    permission_ui_builds = [add("build:" + p, {"isa": "PBXBuildFile", "fileRef": file_refs[p]}) for p in PERMISSION_UI_SOURCES]
    permission_ui_sources_phase = add("phase:photos-permission-ui-sources", {"isa": "PBXSourcesBuildPhase", "buildActionMask": 2147483647, "files": permission_ui_builds, "runOnlyForDeploymentPostprocessing": 0})
    permission_ui_frameworks_phase = add("phase:photos-permission-ui-frameworks", {"isa": "PBXFrameworksBuildPhase", "buildActionMask": 2147483647, "files": [], "runOnlyForDeploymentPostprocessing": 0})
    permission_ui_resources_phase = add("phase:photos-permission-ui-resources", {"isa": "PBXResourcesBuildPhase", "buildActionMask": 2147483647, "files": [], "runOnlyForDeploymentPostprocessing": 0})

    project_configs, target_configs, extension_configs, capture_configs, runtime_configs, permission_ui_configs = [], [], [], [], [], []
    for configuration in ("Debug", "Release"):
        debug = configuration == "Debug"
        project_settings = {
            "ALWAYS_SEARCH_USER_PATHS": "NO", "CLANG_ENABLE_MODULES": "YES",
            "CLANG_ENABLE_OBJC_ARC": "YES", "CLANG_WARN_DOCUMENTATION_COMMENTS": "YES",
            "CLANG_WARN_QUOTED_INCLUDE_IN_FRAMEWORK_HEADER": "YES",
            "COPY_PHASE_STRIP": "NO", "DEBUG_INFORMATION_FORMAT": "dwarf" if debug else "dwarf-with-dsym",
            "ENABLE_STRICT_OBJC_MSGSEND": "YES", "ENABLE_TESTABILITY": "YES" if debug else "NO",
            "GCC_C_LANGUAGE_STANDARD": "gnu17", "GCC_NO_COMMON_BLOCKS": "YES",
            "IPHONEOS_DEPLOYMENT_TARGET": "17.0", "SDKROOT": "iphoneos",
            "SWIFT_VERSION": "5.0", "SWIFT_STRICT_CONCURRENCY": "targeted",
            "SWIFT_OPTIMIZATION_LEVEL": "-Onone" if debug else "-Osize",
        }
        if debug:
            project_settings["ONLY_ACTIVE_ARCH"] = "YES"
            project_settings["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] = "DEBUG $(inherited)"
        else:
            # Keep the dSYM for diagnostics and strip local symbols from the shipped binaries.
            project_settings["DEPLOYMENT_POSTPROCESSING[sdk=iphoneos*]"] = "YES"
            project_settings["STRIP_INSTALLED_PRODUCT[sdk=iphoneos*]"] = "YES"
            project_settings["STRIP_STYLE[sdk=iphoneos*]"] = "non-global"
            project_settings["SWIFT_COMPILATION_MODE"] = "wholemodule"
            project_settings["VALIDATE_PRODUCT"] = "YES"
        target_settings = {
            "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon",
            "ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME": "AccentColor",
            "CODE_SIGN_STYLE": "Automatic", "CURRENT_PROJECT_VERSION": BUILD,
            "CODE_SIGN_ENTITLEMENTS": SHARE_DOWNLOAD_ENTITLEMENTS,
            "ENABLE_USER_SCRIPT_SANDBOXING": "YES", "GENERATE_INFOPLIST_FILE": "NO",
            "INFOPLIST_FILE": "DylanDownloader/Info.plist",
            "LD_RUNPATH_SEARCH_PATHS": ["$(inherited)", "@executable_path/Frameworks"],
            "MARKETING_VERSION": VERSION, "PRODUCT_BUNDLE_IDENTIFIER": "app.dylan.downloader",
            "PRODUCT_NAME": "$(TARGET_NAME)", "SUPPORTED_PLATFORMS": "iphoneos iphonesimulator",
            "SUPPORTS_MACCATALYST": "NO", "SUPPORTS_MAC_DESIGNED_FOR_IPHONE_IPAD": "NO",
            "SUPPORTS_XR_DESIGNED_FOR_IPHONE_IPAD": "NO", "SWIFT_EMIT_LOC_STRINGS": "NO",
            "TARGETED_DEVICE_FAMILY": "1",
        }
        if not debug:
            target_settings["ASSETCATALOG_COMPILER_OPTIMIZATION"] = "space"
        project_configs.append(add("configuration:project:" + configuration, {"isa": "XCBuildConfiguration", "buildSettings": project_settings, "name": configuration}))
        target_configs.append(add("configuration:target:" + configuration, {"isa": "XCBuildConfiguration", "buildSettings": target_settings, "name": configuration}))
        extension_settings = {
            "APPLICATION_EXTENSION_API_ONLY": "YES", "CODE_SIGN_STYLE": "Automatic",
            "CODE_SIGN_ENTITLEMENTS": SHARE_DOWNLOAD_ENTITLEMENTS,
            "CURRENT_PROJECT_VERSION": BUILD, "MARKETING_VERSION": VERSION,
            "ENABLE_USER_SCRIPT_SANDBOXING": "YES", "GENERATE_INFOPLIST_FILE": "NO",
            "INFOPLIST_FILE": "DylanDownloaderSafari/Info.plist",
            "LD_RUNPATH_SEARCH_PATHS": ["$(inherited)", "@executable_path/Frameworks", "@executable_path/../../Frameworks"],
            "PRODUCT_BUNDLE_IDENTIFIER": "app.dylan.downloader.safari-action",
            "PRODUCT_NAME": "$(TARGET_NAME)", "SKIP_INSTALL": "YES",
            "SUPPORTED_PLATFORMS": "iphoneos iphonesimulator", "TARGETED_DEVICE_FAMILY": "1",
            "SUPPORTS_MACCATALYST": "NO", "SUPPORTS_MAC_DESIGNED_FOR_IPHONE_IPAD": "NO",
            "SUPPORTS_XR_DESIGNED_FOR_IPHONE_IPAD": "NO", "SWIFT_EMIT_LOC_STRINGS": "NO",
        }
        extension_configs.append(add("configuration:extension:" + configuration, {"isa": "XCBuildConfiguration", "buildSettings": extension_settings, "name": configuration}))
        capture_settings = dict(extension_settings)
        del capture_settings["CODE_SIGN_ENTITLEMENTS"]
        capture_settings.update({"INFOPLIST_FILE": "KimikoCapture/Info.plist", "PRODUCT_BUNDLE_IDENTIFIER": "app.dylan.downloader.video-helper", "IPHONEOS_DEPLOYMENT_TARGET": "18.0"})
        capture_configs.append(add("configuration:capture:" + configuration, {"isa": "XCBuildConfiguration", "buildSettings": capture_settings, "name": configuration}))
        runtime_settings = {
            "BUNDLE_LOADER": "$(TEST_HOST)", "CODE_SIGN_STYLE": "Automatic",
            "GENERATE_INFOPLIST_FILE": "YES", "PRODUCT_NAME": "$(TARGET_NAME)",
            "PRODUCT_BUNDLE_IDENTIFIER": "app.dylan.downloader.browser-runtime-tests",
            "TEST_HOST": "$(BUILT_PRODUCTS_DIR)/DylanDownloader.app/DylanDownloader",
            "LD_RUNPATH_SEARCH_PATHS": ["$(inherited)", "@executable_path/Frameworks", "@loader_path/Frameworks"],
            "SUPPORTED_PLATFORMS": "iphonesimulator", "TARGETED_DEVICE_FAMILY": "1",
            "SUPPORTS_MACCATALYST": "NO", "SWIFT_EMIT_LOC_STRINGS": "NO",
            "ENABLE_USER_SCRIPT_SANDBOXING": "YES",
            "OTHER_SWIFT_FLAGS": "$(inherited) -D DYLAN_SHARE_RUNTIME_TESTS",
        }
        runtime_configs.append(add("configuration:runtime:" + configuration, {"isa": "XCBuildConfiguration", "buildSettings": runtime_settings, "name": configuration}))
        permission_ui_settings = {
            "CODE_SIGN_STYLE": "Automatic", "GENERATE_INFOPLIST_FILE": "YES",
            "PRODUCT_NAME": "$(TARGET_NAME)",
            "PRODUCT_BUNDLE_IDENTIFIER": "app.dylan.downloader.photos-permission-ui-tests",
            "TEST_TARGET_NAME": "DylanDownloader", "SKIP_INSTALL": "YES",
            "LD_RUNPATH_SEARCH_PATHS": ["$(inherited)", "@executable_path/Frameworks", "@loader_path/Frameworks"],
            "SDKROOT": "iphonesimulator", "SUPPORTED_PLATFORMS": "iphonesimulator",
            "TARGETED_DEVICE_FAMILY": "1", "SUPPORTS_MACCATALYST": "NO",
            "SWIFT_EMIT_LOC_STRINGS": "NO", "ENABLE_USER_SCRIPT_SANDBOXING": "YES",
        }
        permission_ui_configs.append(add("configuration:photos-permission-ui:" + configuration, {"isa": "XCBuildConfiguration", "buildSettings": permission_ui_settings, "name": configuration}))
    project_list = add("configurations:project", {"isa": "XCConfigurationList", "buildConfigurations": project_configs, "defaultConfigurationIsVisible": 0, "defaultConfigurationName": "Release"})
    target_list = add("configurations:target", {"isa": "XCConfigurationList", "buildConfigurations": target_configs, "defaultConfigurationIsVisible": 0, "defaultConfigurationName": "Release"})
    extension_list = add("configurations:extension", {"isa": "XCConfigurationList", "buildConfigurations": extension_configs, "defaultConfigurationIsVisible": 0, "defaultConfigurationName": "Release"})
    capture_list = add("configurations:capture", {"isa": "XCConfigurationList", "buildConfigurations": capture_configs, "defaultConfigurationIsVisible": 0, "defaultConfigurationName": "Release"})
    runtime_list = add("configurations:runtime", {"isa": "XCConfigurationList", "buildConfigurations": runtime_configs, "defaultConfigurationIsVisible": 0, "defaultConfigurationName": "Debug"})
    permission_ui_list = add("configurations:photos-permission-ui", {"isa": "XCConfigurationList", "buildConfigurations": permission_ui_configs, "defaultConfigurationIsVisible": 0, "defaultConfigurationName": "Debug"})
    extension_target = add("target:safari-extension", {
        "isa": "PBXNativeTarget", "buildConfigurationList": extension_list,
        "buildPhases": [extension_sources_phase, extension_frameworks_phase, extension_resources_phase],
        "buildRules": [], "dependencies": [], "name": "DylanDownloaderSafari",
        "productName": "DylanDownloaderSafari", "productReference": extension_product,
        "productType": "com.apple.product-type.app-extension",
    })
    capture_target = add("target:capture-extension", {
        "isa": "PBXNativeTarget", "buildConfigurationList": capture_list,
        "buildPhases": [capture_sources_phase, capture_frameworks_phase, capture_resources_phase],
        "buildRules": [], "dependencies": [], "name": "KimikoCapture",
        "productName": "KimikoCapture", "productReference": capture_product,
        "productType": "com.apple.product-type.app-extension",
    })
    capture_proxy = add("proxy:capture-extension", {"isa": "PBXContainerItemProxy", "containerPortal": identifier("project"), "proxyType": 1, "remoteGlobalIDString": capture_target, "remoteInfo": "KimikoCapture"})
    capture_dependency = add("dependency:capture-extension", {"isa": "PBXTargetDependency", "target": capture_target, "targetProxy": capture_proxy})
    extension_proxy = add("proxy:app-extension", {
        "isa": "PBXContainerItemProxy", "containerPortal": identifier("project"),
        "proxyType": 1, "remoteGlobalIDString": extension_target, "remoteInfo": "DylanDownloaderSafari",
    })
    extension_dependency = add("dependency:app-extension", {"isa": "PBXTargetDependency", "target": extension_target, "targetProxy": extension_proxy})
    target = add("target:app", {
        "isa": "PBXNativeTarget", "buildConfigurationList": target_list,
        "buildPhases": [sources_phase, frameworks_phase, resources_phase, extension_embed_phase, audio_embed_phase],
        "buildRules": [], "dependencies": [extension_dependency, capture_dependency], "name": "DylanDownloader",
        "productName": "DylanDownloader", "productReference": app_product,
        "productType": "com.apple.product-type.application",
    })
    runtime_proxy = add("proxy:runtime-app", {
        "isa": "PBXContainerItemProxy", "containerPortal": identifier("project"),
        "proxyType": 1, "remoteGlobalIDString": target, "remoteInfo": "DylanDownloader",
    })
    runtime_dependency = add("dependency:runtime-app", {"isa": "PBXTargetDependency", "target": target, "targetProxy": runtime_proxy})
    runtime_target = add("target:runtime-tests", {
        "isa": "PBXNativeTarget", "buildConfigurationList": runtime_list,
        "buildPhases": [runtime_sources_phase, runtime_frameworks_phase, runtime_resources_phase],
        "buildRules": [], "dependencies": [runtime_dependency], "name": "BrowserRuntimeTests",
        "productName": "BrowserRuntimeTests", "productReference": runtime_product,
        "productType": "com.apple.product-type.bundle.unit-test",
    })
    permission_ui_proxy = add("proxy:photos-permission-ui-app", {
        "isa": "PBXContainerItemProxy", "containerPortal": identifier("project"),
        "proxyType": 1, "remoteGlobalIDString": target, "remoteInfo": "DylanDownloader",
    })
    permission_ui_dependency = add("dependency:photos-permission-ui-app", {"isa": "PBXTargetDependency", "target": target, "targetProxy": permission_ui_proxy})
    permission_ui_target = add("target:photos-permission-ui-tests", {
        "isa": "PBXNativeTarget", "buildConfigurationList": permission_ui_list,
        "buildPhases": [permission_ui_sources_phase, permission_ui_frameworks_phase, permission_ui_resources_phase],
        "buildRules": [], "dependencies": [permission_ui_dependency], "name": "PhotosPermissionUITests",
        "productName": "PhotosPermissionUITests", "productReference": permission_ui_product,
        "productType": "com.apple.product-type.bundle.ui-testing",
    })
    project = add("project", {
        "isa": "PBXProject", "attributes": {"BuildIndependentTargetsInParallel": "YES", "LastSwiftUpdateCheck": "1600", "LastUpgradeCheck": "1600", "TargetAttributes": {target: {"CreatedOnToolsVersion": "16.0", "ProvisioningStyle": "Automatic"}, extension_target: {"CreatedOnToolsVersion": "16.0", "ProvisioningStyle": "Automatic"}, runtime_target: {"CreatedOnToolsVersion": "16.0", "TestTargetID": target}, permission_ui_target: {"CreatedOnToolsVersion": "16.0", "TestTargetID": target}}},
        "buildConfigurationList": project_list, "compatibilityVersion": "Xcode 14.0",
        "developmentRegion": "en", "hasScannedForEncodings": 0, "knownRegions": ["en", "Base"],
        "mainGroup": main_group, "productRefGroup": products, "projectDirPath": "", "projectRoot": "", "targets": [target, extension_target, capture_target, runtime_target, permission_ui_target],
    })
    content = {"archiveVersion": 1, "classes": {}, "objectVersion": 56, "objects": objects, "rootObject": project}
    return "// !$*UTF8*$!\n" + serialize(content) + "\n", sorted(set(sources + extension_own_sources + CAPTURE_SOURCES)), target


def scheme_contents(target):
    reference = f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{target}" BuildableName="DylanDownloader.app" BlueprintName="DylanDownloader" ReferencedContainer="container:DylanDownloader.xcodeproj" />'
    return f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="1600" version="1.3">
  <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES">
    <BuildActionEntries><BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">{reference}</BuildActionEntry></BuildActionEntries>
  </BuildAction>
  <TestAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv="YES"><Testables /></TestAction>
  <LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" debugServiceExtension="internal" allowLocationSimulation="YES"><BuildableProductRunnable runnableDebuggingMode="0">{reference}</BuildableProductRunnable></LaunchAction>
  <ProfileAction buildConfiguration="Release" shouldUseLaunchSchemeArgsEnv="YES" savedToolIdentifier="" useCustomWorkingDirectory="NO" debugDocumentVersioning="YES"><BuildableProductRunnable runnableDebuggingMode="0">{reference}</BuildableProductRunnable></ProfileAction>
  <AnalyzeAction buildConfiguration="Debug" />
  <ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES" />
</Scheme>
'''


def runtime_scheme_contents(target, live=False):
    app_ref = f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{target}" BuildableName="DylanDownloader.app" BlueprintName="DylanDownloader" ReferencedContainer="container:DylanDownloader.xcodeproj" />'
    test_ref = f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{identifier("target:runtime-tests")}" BuildableName="BrowserRuntimeTests.xctest" BlueprintName="BrowserRuntimeTests" ReferencedContainer="container:DylanDownloader.xcodeproj" />'
    # Live network probes are opt-in. A normal deterministic test run does not
    # contact X or the control website. Both use the same production app host.
    skipped = '' if live else '<SkippedTests><Test Identifier="BrowserLiveProbeTests" /></SkippedTests>'
    return f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="1600" version="1.3">
  <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES">
    <BuildActionEntries>
      <BuildActionEntry buildForTesting="YES" buildForRunning="NO" buildForProfiling="NO" buildForArchiving="NO" buildForAnalyzing="NO">{app_ref}</BuildActionEntry>
      <BuildActionEntry buildForTesting="YES" buildForRunning="NO" buildForProfiling="NO" buildForArchiving="NO" buildForAnalyzing="YES">{test_ref}</BuildActionEntry>
    </BuildActionEntries>
  </BuildAction>
  <TestAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv="NO">
    <Testables><TestableReference skipped="NO" parallelizable="NO">{test_ref}{skipped}</TestableReference></Testables>
    <MacroExpansion>{app_ref}</MacroExpansion>
  </TestAction>
  <LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" debugServiceExtension="internal" allowLocationSimulation="YES"><BuildableProductRunnable runnableDebuggingMode="0">{app_ref}</BuildableProductRunnable></LaunchAction>
  <AnalyzeAction buildConfiguration="Debug" />
</Scheme>
'''


def permission_ui_scheme_contents(target):
    app_ref = f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{target}" BuildableName="DylanDownloader.app" BlueprintName="DylanDownloader" ReferencedContainer="container:DylanDownloader.xcodeproj" />'
    test_ref = f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{identifier("target:photos-permission-ui-tests")}" BuildableName="PhotosPermissionUITests.xctest" BlueprintName="PhotosPermissionUITests" ReferencedContainer="container:DylanDownloader.xcodeproj" />'
    return f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="1600" version="1.3">
  <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES">
    <BuildActionEntries>
      <BuildActionEntry buildForTesting="YES" buildForRunning="NO" buildForProfiling="NO" buildForArchiving="NO" buildForAnalyzing="NO">{app_ref}</BuildActionEntry>
      <BuildActionEntry buildForTesting="YES" buildForRunning="NO" buildForProfiling="NO" buildForArchiving="NO" buildForAnalyzing="YES">{test_ref}</BuildActionEntry>
    </BuildActionEntries>
  </BuildAction>
  <TestAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv="NO">
    <Testables><TestableReference skipped="NO" parallelizable="NO">{test_ref}</TestableReference></Testables>
    <MacroExpansion>{app_ref}</MacroExpansion>
  </TestAction>
  <LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" debugServiceExtension="internal" allowLocationSimulation="YES"><BuildableProductRunnable runnableDebuggingMode="0">{app_ref}</BuildableProductRunnable></LaunchAction>
  <AnalyzeAction buildConfiguration="Debug" />
</Scheme>
'''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Fail if generated files are missing or stale; write nothing.")
    parser.add_argument("--version", action="version", version=VERSION, help="Print the app release version.")
    args = parser.parse_args()
    try:
        contents, sources, target = project_contents()
        capture_path = ROOT / CAPTURE_MANIFEST
        capture = json.loads(capture_path.read_text(encoding="utf-8"))
        capture["version"] = VERSION
        files = {
            capture_path: json.dumps(capture, indent=2, ensure_ascii=False) + "\n",
            PROJECT / "project.pbxproj": contents,
            PROJECT / "xcshareddata/xcschemes/DylanDownloader.xcscheme": scheme_contents(target),
            PROJECT / "xcshareddata/xcschemes/BrowserRuntimeTests.xcscheme": runtime_scheme_contents(target),
            PROJECT / "xcshareddata/xcschemes/BrowserRuntimeDiagnostics.xcscheme": runtime_scheme_contents(target, live=True),
            PROJECT / "xcshareddata/xcschemes/PhotosPermissionUITests.xcscheme": permission_ui_scheme_contents(target),
        }
        stale = []
        for destination, content in files.items():
            if args.check:
                if not destination.exists() or destination.read_text(encoding="utf-8") != content:
                    stale.append(destination.relative_to(ROOT).as_posix())
            else:
                destination.parent.mkdir(parents=True, exist_ok=True)
                destination.write_text(content, encoding="utf-8")
        if stale:
            print("Stale project files: " + ", ".join(stale) + ". Run python3 scripts/generate_project.py", file=sys.stderr)
            return 1
        print(("Validated" if args.check else "Generated") + f" Xcode project with {len(sources)} Swift files.")
        return 0
    except (OSError, ValueError) as error:
        print("Project generation failed: " + str(error), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
