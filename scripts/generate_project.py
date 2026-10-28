#!/usr/bin/env python3
"""Create the standard Xcode project without XcodeGen or other dependencies.

Source discovery is restricted to DylanDownloader/*.swift (recursively).
Stable object identifiers keep generated changes small and reviewable.
"""

import argparse
import hashlib
import json
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parent.parent
APP = ROOT / "DylanDownloader"
PROJECT = ROOT / "DylanDownloader.xcodeproj"


def identifier(value):
    return hashlib.sha256(value.encode("utf-8")).hexdigest()[:24].upper()


def serialize(value, depth=0):
    indent = "\t" * depth
    if isinstance(value, dict):
        rows = ["{"]
        for key, item in value.items():
            rows.append("\t" * (depth + 1) + json.dumps(str(key)) + " = " + serialize(item, depth + 1) + ";")
        return "\n".join(rows + [indent + "}"])
    if isinstance(value, list):
        if not value:
            return "()"
        rows = ["("] + ["\t" * (depth + 1) + serialize(item, depth + 1) + "," for item in value]
        return "\n".join(rows + [indent + ")"])
    if isinstance(value, int):
        return str(value)
    return json.dumps(str(value), ensure_ascii=True)


def project_contents():
    sources = sorted(p.relative_to(ROOT).as_posix() for p in APP.rglob("*.swift"))
    if not sources or "DylanDownloader/DylanDownloaderApp.swift" not in sources:
        raise ValueError("The app entry point DylanDownloader/DylanDownloaderApp.swift is missing.")
    resources = ["DylanDownloader/Assets.xcassets"]
    resources += sorted(p.relative_to(ROOT).as_posix() for p in APP.rglob("*.xcprivacy"))
    for relative in ["DylanDownloader/Info.plist"] + resources:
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
    for relative in sources + ["DylanDownloader/Info.plist"] + resources:
        kind = "sourcecode.swift" if relative.endswith(".swift") else "text.plist.xml"
        if relative.endswith(".xcassets"):
            kind = "folder.assetcatalog"
        file_refs[relative] = add("file:" + relative, {
            "isa": "PBXFileReference", "lastKnownFileType": kind,
            "name": Path(relative).name, "path": relative, "sourceTree": "SOURCE_ROOT",
        })
    app_product = add("product:app", {
        "isa": "PBXFileReference", "explicitFileType": "wrapper.application",
        "includeInIndex": 0, "path": "DylanDownloader.app", "sourceTree": "BUILT_PRODUCTS_DIR",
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
    products = add("group:products", {"isa": "PBXGroup", "children": [app_product], "name": "Products", "sourceTree": "<group>"})
    main_group = add("group:root", {"isa": "PBXGroup", "children": [source_root, products], "sourceTree": "<group>"})
    source_builds = [add("build:" + p, {"isa": "PBXBuildFile", "fileRef": file_refs[p]}) for p in sources]
    resource_builds = [add("build:" + p, {"isa": "PBXBuildFile", "fileRef": file_refs[p]}) for p in resources]
    sources_phase = add("phase:sources", {"isa": "PBXSourcesBuildPhase", "buildActionMask": 2147483647, "files": source_builds, "runOnlyForDeploymentPostprocessing": 0})
    frameworks_phase = add("phase:frameworks", {"isa": "PBXFrameworksBuildPhase", "buildActionMask": 2147483647, "files": [], "runOnlyForDeploymentPostprocessing": 0})
    resources_phase = add("phase:resources", {"isa": "PBXResourcesBuildPhase", "buildActionMask": 2147483647, "files": resource_builds, "runOnlyForDeploymentPostprocessing": 0})

    project_configs, target_configs = [], []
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
            "SWIFT_OPTIMIZATION_LEVEL": "-Onone" if debug else "-O",
        }
        if debug:
            project_settings["ONLY_ACTIVE_ARCH"] = "YES"
            project_settings["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] = "DEBUG $(inherited)"
        else:
            project_settings["SWIFT_COMPILATION_MODE"] = "wholemodule"
            project_settings["VALIDATE_PRODUCT"] = "YES"
        target_settings = {
            "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon",
            "ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME": "AccentColor",
            "CODE_SIGN_STYLE": "Automatic", "CURRENT_PROJECT_VERSION": "2",
            "ENABLE_USER_SCRIPT_SANDBOXING": "YES", "GENERATE_INFOPLIST_FILE": "NO",
            "INFOPLIST_FILE": "DylanDownloader/Info.plist",
            "LD_RUNPATH_SEARCH_PATHS": ["$(inherited)", "@executable_path/Frameworks"],
            "MARKETING_VERSION": "0.1.1", "PRODUCT_BUNDLE_IDENTIFIER": "app.dylan.downloader",
            "PRODUCT_NAME": "$(TARGET_NAME)", "SUPPORTED_PLATFORMS": "iphoneos iphonesimulator",
            "SUPPORTS_MACCATALYST": "NO", "SUPPORTS_MAC_DESIGNED_FOR_IPHONE_IPAD": "NO",
            "SUPPORTS_XR_DESIGNED_FOR_IPHONE_IPAD": "NO", "SWIFT_EMIT_LOC_STRINGS": "NO",
            "TARGETED_DEVICE_FAMILY": "1",
        }
        project_configs.append(add("configuration:project:" + configuration, {"isa": "XCBuildConfiguration", "buildSettings": project_settings, "name": configuration}))
        target_configs.append(add("configuration:target:" + configuration, {"isa": "XCBuildConfiguration", "buildSettings": target_settings, "name": configuration}))
    project_list = add("configurations:project", {"isa": "XCConfigurationList", "buildConfigurations": project_configs, "defaultConfigurationIsVisible": 0, "defaultConfigurationName": "Release"})
    target_list = add("configurations:target", {"isa": "XCConfigurationList", "buildConfigurations": target_configs, "defaultConfigurationIsVisible": 0, "defaultConfigurationName": "Release"})
    target = add("target:app", {
        "isa": "PBXNativeTarget", "buildConfigurationList": target_list,
        "buildPhases": [sources_phase, frameworks_phase, resources_phase],
        "buildRules": [], "dependencies": [], "name": "DylanDownloader",
        "productName": "DylanDownloader", "productReference": app_product,
        "productType": "com.apple.product-type.application",
    })
    project = add("project", {
        "isa": "PBXProject", "attributes": {"BuildIndependentTargetsInParallel": "YES", "LastSwiftUpdateCheck": "1600", "LastUpgradeCheck": "1600", "TargetAttributes": {target: {"CreatedOnToolsVersion": "16.0", "ProvisioningStyle": "Automatic"}}},
        "buildConfigurationList": project_list, "compatibilityVersion": "Xcode 14.0",
        "developmentRegion": "en", "hasScannedForEncodings": 0, "knownRegions": ["en", "Base"],
        "mainGroup": main_group, "productRefGroup": products, "projectDirPath": "", "projectRoot": "", "targets": [target],
    })
    content = {"archiveVersion": 1, "classes": {}, "objectVersion": 56, "objects": objects, "rootObject": project}
    return "// !$*UTF8*$!\n" + serialize(content) + "\n", sources, target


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


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Fail if generated files are missing or stale; write nothing.")
    args = parser.parse_args()
    try:
        contents, sources, target = project_contents()
        files = {
            PROJECT / "project.pbxproj": contents,
            PROJECT / "xcshareddata/xcschemes/DylanDownloader.xcscheme": scheme_contents(target),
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
