#!/bin/bash
# Actual production WKWebView/SwiftUI execution on a fresh disposable iPhone
# simulator. No signing, account login, physical device, or old simulator data.
set -euo pipefail

project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$project_root"

scheme="BrowserRuntimeTests"
if [[ "${1:-}" == "--live" && "$#" -eq 1 ]]; then
  scheme="BrowserRuntimeDiagnostics"
elif [[ "$#" -ne 0 ]]; then
  printf '%s\n' 'Usage: bash scripts/test-browser-runtime.sh [--live]' >&2
  exit 2
fi
if [[ "$(uname -s)" != "Darwin" ]]; then
  printf '%s\n' 'Browser runtime tests require macOS, full Xcode, and an installed iOS Simulator runtime.' >&2
  exit 1
fi

output_dir="$project_root/build/BrowserRuntime"
mkdir -p "$output_dir"
python3 scripts/generate_project.py --check
xcodebuild -version > "$output_dir/xcode-version.txt"
xcrun simctl list --json runtimes > "$output_dir/available-runtimes.json"
xcrun simctl list --json devicetypes > "$output_dir/available-device-types.json"

# Choose a current installed iOS runtime and a compatible iPhone device type.
# Never reuse a developer's existing simulator: cleanup only removes ours.
python3 - "$output_dir" <<'PY'
import json
from pathlib import Path
import sys

root = Path(sys.argv[1])
runtimes = json.loads((root / 'available-runtimes.json').read_text())['runtimes']
devices = json.loads((root / 'available-device-types.json').read_text())['devicetypes']
def version(text):
    return tuple(int(p) for p in text.split('.') if p.isdigit())
ios = [r for r in runtimes if r.get('isAvailable') and r['identifier'].startswith('com.apple.CoreSimulator.SimRuntime.iOS-')]
if not ios:
    raise SystemExit('No installed, available iOS Simulator runtime. Install it through Xcode before running this gate.')
runtime = max(ios, key=lambda r: version(r.get('version', '0')))
major, minor, *tail = version(runtime['version']) + (0, 0)
packed_version = major * 65536 + minor * 256 + (tail[0] if tail else 0)
phones = [d for d in devices if d.get('productFamily') == 'iPhone' or d.get('name', '').startswith('iPhone')]
phones = [d for d in phones if d.get('minRuntimeVersion', 0) <= packed_version <= d.get('maxRuntimeVersion', 4294967295)]
if not phones:
    raise SystemExit('No compatible iPhone device type for the installed iOS runtime.')
# Prefer a recent standard-sized phone; pick by minimum supported runtime.
phone = max(phones, key=lambda d: (d.get('minRuntimeVersion', 0), 'Pro Max' not in d.get('name', ''), d['identifier']))
(root / 'selected-runtime.txt').write_text(runtime['identifier'] + '\n')
(root / 'selected-device.txt').write_text(phone['identifier'] + '\n')
(root / 'runtime-selection.json').write_text(json.dumps({'runtime': runtime['identifier'], 'runtimeVersion': runtime['version'], 'deviceType': phone['identifier'], 'deviceName': phone['name']}, indent=2) + '\n')
print('Selected', phone['name'], 'with iOS', runtime['version'])
PY

runtime_id="$(cat "$output_dir/selected-runtime.txt")"
device_type="$(cat "$output_dir/selected-device.txt")"
simulator_id="$(xcrun simctl create "DylanBrowserRuntime-${GITHUB_RUN_ID:-local}-$$" "$device_type" "$runtime_id")"
cleanup() {
  xcrun simctl shutdown "$simulator_id" >/dev/null 2>&1 || true
  xcrun simctl delete "$simulator_id" >/dev/null 2>&1 || true
}
trap cleanup EXIT
printf '%s\n' "$simulator_id" > "$output_dir/disposable-simulator-id.txt"
xcrun simctl boot "$simulator_id"
xcrun simctl bootstatus "$simulator_id" -b

# A unique result path avoids deleting previous evidence when the command is
# repeated locally. The workflow uploads this entire directory even on failure.
result_bundle="$output_dir/BrowserRuntime-$(date -u +%Y%m%dT%H%M%SZ).xcresult"
printf '%s\n' "$result_bundle" > "$output_dir/result-bundle-path.txt"
build_arguments=(
  -project "$project_root/DylanDownloader.xcodeproj" \
  -scheme "$scheme" \
  -configuration Debug \
  -destination "platform=iOS Simulator,id=$simulator_id" \
  -destination-timeout 60 \
  -derivedDataPath "$project_root/build/DerivedData-browser-runtime" \
  -parallel-testing-enabled NO \
  -maximum-concurrent-test-simulator-destinations 1 \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=
)
set +e
xcodebuild "${build_arguments[@]}" build-for-testing 2>&1 | tee "$output_dir/xcodebuild-browser-runtime.log"
test_status=${PIPESTATUS[0]}
set -e
if [[ "$test_status" -eq 0 ]]; then
  # Only this disposable simulator test host receives read access. Production
  # bundles request add-only access and never read the user's Photos library.
  test_app="$project_root/build/DerivedData-browser-runtime/Build/Products/Debug-iphonesimulator/DylanDownloader.app"
  python3 - "$test_app/Info.plist" <<'PY'
from pathlib import Path
import plistlib
import sys
path = Path(sys.argv[1])
info = plistlib.loads(path.read_bytes())
info['NSPhotoLibraryUsageDescription'] = 'Read only synthetic test assets in this disposable simulator to verify original video and GIF bytes.'
path.write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_BINARY))
PY
  xcrun simctl install "$simulator_id" "$test_app"
  xcrun simctl privacy "$simulator_id" grant photos app.dylan.downloader
  xcrun simctl privacy "$simulator_id" grant photos-add app.dylan.downloader
  set +e
  xcodebuild "${build_arguments[@]}" -resultBundlePath "$result_bundle" test-without-building 2>&1 | tee -a "$output_dir/xcodebuild-browser-runtime.log"
  test_status=${PIPESTATUS[0]}
  set -e
fi

python3 - "$output_dir/xcodebuild-browser-runtime.log" "$output_dir" "$test_status" "$scheme" <<'PY'
import json
from pathlib import Path
import re
import sys

log, out, status, scheme = Path(sys.argv[1]), Path(sys.argv[2]), int(sys.argv[3]), sys.argv[4]
text = log.read_text(errors='replace')
reports = []
decoder = json.JSONDecoder()
# WebKit can interleave its stderr diagnostics around a complete report. Read
# one exact JSON object after the marker, not every brace through line ending.
for match in re.finditer(r'BROWSER_RUNTIME_REPORT ([A-Za-z0-9_-]+) (?=\{)', text):
    label = match.group(1)
    try:
        report, _ = decoder.raw_decode(text, match.end())
    except json.JSONDecodeError:
        continue
    if not isinstance(report, dict):
        continue
    (out / (label + '.json')).write_text(json.dumps(report, indent=2, sort_keys=True) + '\n')
    reports.append({'label': label,
                    'outcome': report.get('outcome', 'fixture-recorded' if report.get('fixtureOnly') is True else None),
                    'mode': report.get('mode'), 'fixtureOnly': report.get('fixtureOnly') is True})
expected = {
    'production-layout', 'deterministic-cancel-preserves-document',
    'safari-exact-post-parity', 'safari-gif-source', 'safari-reject-unowned',
    'safari-stream-only', 'safari-reel-cover-filter',
    'shared-url-input', 'shared-page-precedence', 'shared-input-invalid',
    'shared-input-cancel', 'shared-link-video-policy',
    'hls-vod-passthrough',
    'share-action-configuration', 'shared-mixed-representations',
    'shared-page-with-previews', 'shared-previews-rejected',
    'x-source-precedence', 'x-lazy-player', 'x-post-ownership',
    'x-delayed-source', 'x-bounded-retry',
    'safari-discovery-recovery', 'safari-extension-installation', 'photos-save-ui-state',
    'generic-quality-choices', 'photos-gif-original', 'photos-video-original', 'photos-save-policy',
}
if scheme == 'BrowserRuntimeDiagnostics':
    expected |= {'legacy-default-wk-x-baseline', 'production-https-control', 'production-reported-x-post'}
missing = sorted(expected - {r['label'] for r in reports})
driver_status = status if status else (1 if missing else 0)
(out / 'driver-summary.json').write_text(json.dumps({'xcodebuildExitCode': status, 'driverExitCode': driver_status, 'scheme': scheme, 'reports': reports, 'missingReports': missing, 'note': 'Legacy WK baseline is diagnostic only; fixed production live probes assert document commit and visible body. Shared scanner, item-provider intake, and link policy checks use local fixtures, not a real Chrome or Safari extension host. No physical-device behavior is asserted.'}, indent=2) + '\n')
print('Browser runtime exit code:', status)
for report in reports:
    print(report['label'] + ': ' + str(report['outcome']))
if missing:
    print('Missing runtime evidence:', ', '.join(missing))
raise SystemExit(driver_status)
PY
exit "$test_status"
