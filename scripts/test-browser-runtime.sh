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
  if [[ -n "${permission_monitor_pid:-}" ]]; then
    kill "$permission_monitor_pid" >/dev/null 2>&1 || true
    wait "$permission_monitor_pid" >/dev/null 2>&1 || true
  fi
  xcrun simctl shutdown "$simulator_id" >/dev/null 2>&1 || true
  xcrun simctl delete "$simulator_id" >/dev/null 2>&1 || true
}
trap cleanup EXIT
printf '%s\n' "$simulator_id" > "$output_dir/disposable-simulator-id.txt"
xcrun simctl boot "$simulator_id"
python3 - "$simulator_id" "$output_dir/simulator-boot.log" <<'PY'
from pathlib import Path
import subprocess
import sys

simulator, log_name = sys.argv[1:]
log = Path(log_name)
status = 0
with log.open('w') as output:
    try:
        result = subprocess.run(['xcrun', 'simctl', 'bootstatus', simulator, '-b'],
                                stdout=output, stderr=subprocess.STDOUT, timeout=180)
        status = result.returncode
    except subprocess.TimeoutExpired:
        output.write('\nThe disposable simulator did not finish booting within 180 seconds.\n')
        status = 124
print(log.read_text(errors='replace'), end='')
raise SystemExit(status)
PY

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
permission_status=0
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
  # xcodebuild may reinstall the host before launching tests. Grant only after
  # a running fixture identifies the exact simulator and host bundle. A full
  # photos grant covers import + readback; do not follow it with photos-add.
  python3 - "$simulator_id" "$output_dir/xcodebuild-browser-runtime.log" "$output_dir/photos-fixture-permission.json" >"$output_dir/photos-fixture-permission.log" 2>&1 <<'PY' &
from datetime import datetime, timezone
import json
from pathlib import Path
import subprocess
import sys
import time
import uuid

simulator, log_name, record_name = sys.argv[1:]
expected_uuid = uuid.UUID(simulator)
expected_bundle = 'app.dylan.downloader'
marker = 'DYLAN_PHOTOS_FIXTURE_AUTH_REQUEST '
decoder = json.JSONDecoder()
deadline = time.monotonic() + 180
record = Path(record_name)
pending = ''

def save(value):
    value['fixtureOnly'] = True
    value['recordedUTC'] = datetime.now(timezone.utc).isoformat()
    record.write_text(json.dumps(value, indent=2) + '\n')

with Path(log_name).open() as log:
    log.seek(0, 2)
    while time.monotonic() < deadline:
        chunk = log.read()
        if not chunk:
            time.sleep(0.1)
            continue
        pending = (pending + chunk)[-131072:]
        offset = pending.find(marker)
        if offset < 0:
            continue
        start = offset + len(marker)
        try:
            request, consumed = decoder.raw_decode(pending, start)
        except json.JSONDecodeError:
            continue
        pending = pending[start + consumed:]
        try:
            valid = (isinstance(request, dict) and request.get('fixtureOnly') is True
                     and request.get('bundleIdentifier') == expected_bundle
                     and uuid.UUID(request.get('simulatorUDID', '')) == expected_uuid)
        except (ValueError, TypeError, AttributeError):
            valid = False
        if not valid:
            save({'status': 'rejected-target', 'request': request})
            raise SystemExit('Refused a Photos permission request outside the disposable test host.')
        result = subprocess.run(
            ['xcrun', 'simctl', 'privacy', simulator, 'grant', 'photos', expected_bundle],
            text=True, capture_output=True, timeout=20)
        save({'status': 'granted' if result.returncode == 0 else 'grant-failed',
              'simulatorUDID': simulator, 'bundleIdentifier': expected_bundle,
              'service': 'photos', 'request': request, 'returnCode': result.returncode,
              'diagnostic': result.stderr.strip()[:2000]})
        if result.returncode:
            raise SystemExit('The Photos fixture permission grant failed: ' + result.stderr.strip())
        print('Granted Photos access to the running fixture in the disposable simulator.', flush=True)
        break
    else:
        save({'status': 'no-request-before-timeout'})
        raise SystemExit('No running Photos fixture requested its permission grant within the bound.')
PY
  permission_monitor_pid=$!

  set +e
  xcodebuild "${build_arguments[@]}" -resultBundlePath "$result_bundle" \
    -test-timeouts-enabled YES -default-test-execution-time-allowance 120 \
    -maximum-test-execution-time-allowance 180 test-without-building 2>&1 | tee -a "$output_dir/xcodebuild-browser-runtime.log"
  test_status=${PIPESTATUS[0]}
  set -e
  if kill -0 "$permission_monitor_pid" >/dev/null 2>&1; then
    kill "$permission_monitor_pid" >/dev/null 2>&1 || true
  fi
  set +e
  wait "$permission_monitor_pid"
  permission_status=$?
  set -e
  permission_monitor_pid=""
  cat "$output_dir/photos-fixture-permission.log"
fi

python3 - "$output_dir/xcodebuild-browser-runtime.log" "$output_dir" "$test_status" "$scheme" "$permission_status" <<'PY'
import json
from pathlib import Path
import re
import sys

log, out, status, scheme, permission_status = Path(sys.argv[1]), Path(sys.argv[2]), int(sys.argv[3]), sys.argv[4], int(sys.argv[5])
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
    'photos-fixture-authorization',
}
if scheme == 'BrowserRuntimeDiagnostics':
    expected |= {'legacy-default-wk-x-baseline', 'production-https-control', 'production-reported-x-post'}
missing = sorted(expected - {r['label'] for r in reports})
driver_status = status if status else (1 if missing or permission_status else 0)
(out / 'driver-summary.json').write_text(json.dumps({'xcodebuildExitCode': status, 'driverExitCode': driver_status, 'permissionWatcherExitCode': permission_status, 'scheme': scheme, 'reports': reports, 'missingReports': missing, 'note': 'Legacy WK baseline is diagnostic only; fixed production live probes assert document commit and visible body. Shared scanner, item-provider intake, and link policy checks use local fixtures, not a real Chrome or Safari extension host. No physical-device behavior is asserted.'}, indent=2) + '\n')
print('Browser runtime exit code:', status)
print('Photos permission watcher exit code:', permission_status)
for report in reports:
    print(report['label'] + ': ' + str(report['outcome']))
if missing:
    print('Missing runtime evidence:', ', '.join(missing))
raise SystemExit(driver_status)
PY
exit "$test_status"
