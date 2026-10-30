#!/bin/bash
# Produce an unsigned device IPA for signing by the user's installation tool.
# No Apple account, signing certificate, provisioning profile or secret needed.
set -euo pipefail

project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$project_root"
bash scripts/verify.sh

app_path="$project_root/build/DerivedData-device/Build/Products/Release-iphoneos/DylanDownloader.app"
[[ -d "$app_path" ]] || { printf '%s\n' "The device app bundle was not produced." >&2; exit 1; }
[[ -x "$app_path/DylanDownloader" ]] || { printf '%s\n' "The compiled app executable is missing." >&2; exit 1; }
python3 scripts/inspect_icon_catalog.py "$app_path"
architectures="$(xcrun lipo -archs "$app_path/DylanDownloader")"
[[ "$architectures" == "arm64" ]] || { printf '%s\n' "Expected an arm64 iPhone binary, got: $architectures" >&2; exit 1; }
extension_path="$app_path/PlugIns/DylanDownloaderSafari.appex"
[[ -x "$extension_path/DylanDownloaderSafari" ]] || { printf '%s\n' "The compiled Safari Action extension is missing." >&2; exit 1; }
extension_architectures="$(xcrun lipo -archs "$extension_path/DylanDownloaderSafari")"
[[ "$extension_architectures" == "arm64" ]] || { printf '%s\n' "Expected an arm64 Safari action, got: $extension_architectures" >&2; exit 1; }

mkdir -p "$project_root/dist"
work_dir="$(mktemp -d "$project_root/build/ipa.XXXXXX")"
trap 'rm -rf -- "$work_dir"' EXIT
mkdir "$work_dir/Payload"
/usr/bin/ditto --norsrc --noextattr "$app_path" "$work_dir/Payload/DylanDownloader.app"

# Refuse to accidentally package a previously signed build or account profile.
if [[ -e "$work_dir/Payload/DylanDownloader.app/embedded.mobileprovision" || -e "$work_dir/Payload/DylanDownloader.app/_CodeSignature" ]]; then
  printf '%s\n' "Expected an unsigned app. Remove old build output and rerun; no profile will be packaged." >&2
  exit 1
fi

ipa_name="DylanDownloader-0.1.10-unsigned.ipa"
COPYFILE_DISABLE=1 /usr/bin/ditto -c -k --norsrc --noextattr --keepParent "$work_dir/Payload" "$work_dir/$ipa_name"
python3 scripts/inspect_ipa.py "$work_dir/$ipa_name"
mv -f "$work_dir/$ipa_name" "$project_root/dist/$ipa_name"
python3 scripts/write_build_record.py "$project_root/dist/$ipa_name"
printf '\n%s\n' "Built: $project_root/dist/$ipa_name" "This unsigned IPA must be signed and installed with your own Apple account through AltStore Classic/AltServer or Xcode. Keep its Save with Dylan extension when installing. It cannot be installed by opening it in Safari."
