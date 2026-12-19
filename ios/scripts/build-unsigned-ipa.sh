#!/bin/bash
# Run the complete local Apple gate and publish one unsigned, verified bundle.
set -euo pipefail

project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$project_root"
if [[ "$#" -ne 0 ]]; then
  printf '%s\n' 'Usage: bash scripts/build-unsigned-ipa.sh' >&2
  exit 2
fi
if [[ "$(uname -s)" != "Darwin" ]]; then
  printf '%s\n' 'Building the iPhone app requires macOS, full Xcode, and the iOS platform. No IPA was created.' >&2
  exit 1
fi
command -v python3 >/dev/null || { printf '%s\n' 'Python 3 is required.' >&2; exit 1; }
version="$(python3 scripts/generate_project.py --version)"
xcrun --find swift >/dev/null
xcrun --sdk iphoneos --show-sdk-path >/dev/null
xcrun --sdk iphonesimulator --show-sdk-path >/dev/null

export DYLAN_SIMULATOR_RUNTIME_VERSION="${DYLAN_SIMULATOR_RUNTIME_VERSION:-26.1}"
export DYLAN_SIMULATOR_DEVICE_NAME="${DYLAN_SIMULATOR_DEVICE_NAME:-iPhone 16}"
mkdir -p "$project_root/build" "$project_root/dist"
# verify.sh shares its compile output paths. Never let two packaging attempts
# race over those products or the compiled-icon inspection output.
lock_dir="$project_root/build/local-build.lock"
if ! mkdir "$lock_dir" 2>/dev/null; then
  printf '%s\n' "Another local build owns $lock_dir. If a previous build was interrupted, confirm it has stopped before removing that lock directory." >&2
  exit 1
fi
run_dir=""
cleanup() {
  status=$?
  trap - EXIT
  rm -f -- "$lock_dir/pid"
  rmdir "$lock_dir" 2>/dev/null || true
  if [[ "$status" -ne 0 && -n "$run_dir" ]]; then
    printf '\n%s\n' "Build stopped. No completed output was published for this attempt." "Diagnostics: $run_dir" >&2
  fi
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
printf '%s\n' "$$" > "$lock_dir/pid"
run_dir="$(mktemp -d "$project_root/build/local-build.XXXXXX")"
manifest="$run_dir/source-manifest.json"
python3 scripts/source_manifest.py create "$manifest"

# Fresh directories and a checked source snapshot replace external success
# flags. All stages below must actually finish during this same attempt.
python3 scripts/render_icon_previews.py --output-dir "$run_dir/icon-previews" 2>&1 | tee "$run_dir/icon-renders.log"
bash scripts/verify.sh 2>&1 | tee "$run_dir/verify.log"
python3 scripts/source_manifest.py check "$manifest"
bash scripts/test-browser-runtime.sh --live --run-directory "$run_dir" 2>&1 | tee "$run_dir/native-stage.log"
python3 scripts/source_manifest.py check "$manifest"

app_path="$project_root/build/DerivedData-device/Build/Products/Release-iphoneos/DylanDownloader.app"
[[ -d "$app_path" ]] || { printf '%s\n' 'The device app bundle was not produced.' >&2; exit 1; }
[[ -x "$app_path/DylanDownloader" ]] || { printf '%s\n' 'The compiled app executable is missing.' >&2; exit 1; }
python3 scripts/inspect_icon_catalog.py "$app_path" 2>&1 | tee "$run_dir/compiled-icon.log"
cp "$project_root/build/icon-previews/compiled-icon-record.json" "$run_dir/icon-previews/compiled-icon-record.json"
cp "$project_root/build/icon-previews/compiled-assets.json" "$run_dir/icon-previews/compiled-assets.json"
architectures="$(xcrun lipo -archs "$app_path/DylanDownloader")"
[[ "$architectures" == "arm64" ]] || { printf '%s\n' "Expected an arm64 iPhone binary, got: $architectures" >&2; exit 1; }
extension_path="$app_path/PlugIns/DylanDownloaderSafari.appex"
[[ -x "$extension_path/DylanDownloaderSafari" ]] || { printf '%s\n' 'The compiled Share extension is missing.' >&2; exit 1; }
extension_architectures="$(xcrun lipo -archs "$extension_path/DylanDownloaderSafari")"
[[ "$extension_architectures" == "arm64" ]] || { printf '%s\n' "Expected an arm64 Share extension, got: $extension_architectures" >&2; exit 1; }

package_dir="$run_dir/package"
mkdir "$package_dir" "$run_dir/Payload"
/usr/bin/ditto --norsrc --noextattr "$app_path" "$run_dir/Payload/DylanDownloader.app"

# Refuse to accidentally package a previously signed build or account profile.
if [[ -e "$run_dir/Payload/DylanDownloader.app/embedded.mobileprovision" || -e "$run_dir/Payload/DylanDownloader.app/_CodeSignature" ]]; then
  printf '%s\n' 'Expected an unsigned app. A signed build or account profile will not be packaged.' >&2
  exit 1
fi

# AltStore reads capability declarations from the code signature before it
# provisions and signs the app. Carry the group in an ad-hoc signature and
# leave accounts, certificates and provisioning profiles out of the package.
payload="$run_dir/Payload/DylanDownloader.app"
entitlements="$project_root/DylanDownloader/ShareDownloads.entitlements"
/usr/bin/codesign --force --sign - --timestamp=none "$payload/Frameworks/KimikoAudioCodecs.framework"
/usr/bin/codesign --force --sign - --timestamp=none "$payload/PlugIns/KimikoCapture.appex"
/usr/bin/codesign --force --sign - --timestamp=none --generate-entitlement-der \
  --entitlements "$entitlements" "$payload/PlugIns/DylanDownloaderSafari.appex"
/usr/bin/codesign --force --sign - --timestamp=none --generate-entitlement-der \
  --entitlements "$entitlements" "$payload"
/usr/bin/codesign --verify --deep --strict "$payload"

ipa_name="KimikosDownloader-$version-unsigned.ipa"
COPYFILE_DISABLE=1 /usr/bin/ditto -c -k --norsrc --noextattr --keepParent "$run_dir/Payload" "$package_dir/$ipa_name"
python3 scripts/inspect_ipa.py "$package_dir/$ipa_name"
python3 scripts/write_build_record.py "$package_dir/$ipa_name" --run-directory "$run_dir"
python3 scripts/source_manifest.py check "$manifest"

# Rename a complete directory on the same filesystem. A failed record or
# checksum check leaves its staged files in the diagnostic directory, not dist.
run_token="${run_dir##*.}"
release_dir="$project_root/dist/KimikosDownloader-$version-local-$(date -u +%Y%m%dT%H%M%SZ)-$run_token"
python3 - "$package_dir" "$release_dir" <<'PY'
import os
from pathlib import Path
import sys
source, destination = map(Path, sys.argv[1:])
if destination.exists():
    raise SystemExit('The completed output directory already exists; refusing to replace it.')
os.rename(source, destination)
PY
printf '\n%s\n' "Completed local build: $release_dir" "IPA: $release_dir/$ipa_name" "Evidence: $run_dir" 'This IPA carries the shared download capability. Sign it with AltStore and keep the Save with Kimiko extension.'
