#!/bin/bash
# Full Apple SDK build gate. This does not sign, install, or publish the app.
set -euo pipefail

project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$project_root"

if [[ "$(uname -s)" != "Darwin" ]]; then
  printf '%s\n' "Full iOS verification requires macOS with full Xcode and the iOS platform installed." "On Linux, run python3 scripts/validate_project.py and swift test separately."
  exit 1
fi

command -v python3 >/dev/null || { printf '%s\n' "Python 3 is required to validate the project." >&2; exit 1; }
xcrun --find swift >/dev/null
xcrun --sdk iphoneos --show-sdk-path >/dev/null
xcrun --sdk iphonesimulator --show-sdk-path >/dev/null

python3 scripts/generate_project.py --check
python3 scripts/validate_project.py
plutil -lint DylanDownloader/Info.plist DylanDownloaderSafari/Info.plist DylanDownloader/PrivacyInfo.xcprivacy DylanDownloader.xcodeproj/project.pbxproj
xcodebuild -version
xcrun swift --version
bash scripts/prepare-audio-codecs.sh

# Only portable Foundation core sources are in this package. The builds below
# additionally type-check the real app and extension UIKit/WebKit/URLSession code.
xcrun swift test --package-path "$project_root" --scratch-path "$project_root/build/SwiftPackage"

xcodebuild \
  -project "$project_root/DylanDownloader.xcodeproj" \
  -scheme DylanDownloader \
  -configuration Debug \
  -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath "$project_root/build/DerivedData-simulator" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= \
  build

xcodebuild \
  -project "$project_root/DylanDownloader.xcodeproj" \
  -scheme DylanDownloader \
  -configuration Release \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "$project_root/build/DerivedData-device" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= \
  build

printf '%s\n' "Core tests, simulator app/extension compilation, and unsigned device app/extension compilation passed." "A simulator/device build is not a device behavior test; use the checklist in BUILDING.md before relying on the app."
