#!/bin/bash
# Actual production WKWebView/SwiftUI execution on a fresh disposable iPhone
# simulator. No signing, account login, physical device, or old simulator data.
set -euo pipefail

project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$project_root"

scheme="BrowserRuntimeTests"
run_dir=""
while [[ "$#" -gt 0 ]]; do
  case "$1" in
    --live) scheme="BrowserRuntimeDiagnostics"; shift ;;
    --run-directory)
      [[ "$#" -ge 2 && -n "$2" && -z "$run_dir" ]] || { printf '%s\n' 'Expected one --run-directory path.' >&2; exit 2; }
      run_dir="$2"
      shift 2
      ;;
    *) printf '%s\n' 'Usage: bash scripts/test-browser-runtime.sh [--live] [--run-directory path]' >&2; exit 2 ;;
  esac
done
if [[ "$(uname -s)" != "Darwin" ]]; then
  printf '%s\n' 'Browser runtime tests require macOS, full Xcode, and an installed iOS Simulator runtime.' >&2
  exit 1
fi

command -v python3 >/dev/null || { printf '%s\n' 'Python 3 is required.' >&2; exit 1; }
export DYLAN_SIMULATOR_RUNTIME_VERSION="${DYLAN_SIMULATOR_RUNTIME_VERSION:-26.1}"
export DYLAN_SIMULATOR_DEVICE_NAME="${DYLAN_SIMULATOR_DEVICE_NAME:-iPhone 16}"
if [[ -z "$run_dir" ]]; then
  mkdir -p "$project_root/build"
  run_dir="$(mktemp -d "$project_root/build/browser-runtime.XXXXXX")"
  python3 scripts/source_manifest.py create "$run_dir/source-manifest.json"
else
  run_dir="$(cd "$run_dir" && pwd)"
  python3 scripts/source_manifest.py check "$run_dir/source-manifest.json"
fi
output_dir="$run_dir/BrowserRuntime"
# Refuse to consume an earlier attempt's logs or fixture reports.
mkdir "$output_dir"
printf '%s\n' "Native runtime evidence: $output_dir"
python3 scripts/generate_project.py --check
xcodebuild -version > "$output_dir/xcode-version.txt"
xcrun simctl list --json runtimes > "$output_dir/available-runtimes.json"
xcrun simctl list --json devicetypes > "$output_dir/available-device-types.json"

# Require the explicitly selected installed runtime and iPhone device type.
# Never reuse a developer's existing simulator: cleanup only removes ours.
python3 - "$output_dir" <<'PY'
import json
import os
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
requested_runtime = os.environ['DYLAN_SIMULATOR_RUNTIME_VERSION']
matches = [r for r in ios if r.get('version') == requested_runtime]
if len(matches) != 1:
    raise SystemExit('Requested installed iOS runtime is unavailable: ' + requested_runtime)
runtime = matches[0]
major, minor, *tail = version(runtime['version']) + (0, 0)
packed_version = major * 65536 + minor * 256 + (tail[0] if tail else 0)
phones = [d for d in devices if d.get('productFamily') == 'iPhone' or d.get('name', '').startswith('iPhone')]
phones = [d for d in phones if d.get('minRuntimeVersion', 0) <= packed_version <= d.get('maxRuntimeVersion', 4294967295)]
if not phones:
    raise SystemExit('No compatible iPhone device type for the installed iOS runtime.')
requested_device = os.environ['DYLAN_SIMULATOR_DEVICE_NAME']
matches = [d for d in phones if d.get('name') == requested_device]
if len(matches) != 1:
    raise SystemExit('Requested compatible iPhone type is unavailable: ' + requested_device)
phone = matches[0]
(root / 'selected-runtime.txt').write_text(runtime['identifier'] + '\n')
(root / 'selected-device.txt').write_text(phone['identifier'] + '\n')
(root / 'runtime-selection.json').write_text(json.dumps({'runtime': runtime['identifier'], 'runtimeVersion': runtime['version'], 'deviceType': phone['identifier'], 'deviceName': phone['name']}, indent=2) + '\n')
print('Selected', phone['name'], 'with iOS', runtime['version'])
PY

runtime_id="$(cat "$output_dir/selected-runtime.txt")"
device_type="$(cat "$output_dir/selected-device.txt")"
simulator_id="$(xcrun simctl create "DylanBrowserRuntime-local-$(date -u +%Y%m%dT%H%M%SZ)-$$" "$device_type" "$runtime_id")"
cleanup() {
  python3 - "$simulator_id" <<'PYCLEANUP' || true
import subprocess
import sys

simulator = sys.argv[1]
for command in ('shutdown', 'delete'):
    try:
        subprocess.run(['xcrun', 'simctl', command, simulator], timeout=45,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        print(f'Disposable simulator {command} exceeded 45 seconds.', file=sys.stderr)
PYCLEANUP
}
trap cleanup EXIT
printf '%s\n' "$simulator_id" > "$output_dir/disposable-simulator-id.txt"
boot_disposable_simulator() {
  python3 - "$simulator_id" "$1" "${2:-}" <<'PY'
from pathlib import Path
import subprocess
import sys

simulator, log_name, restart = sys.argv[1:]
log = Path(log_name)

def shutdown():
    try:
        subprocess.run(['xcrun', 'simctl', 'shutdown', simulator], check=True, timeout=90)
    except subprocess.TimeoutExpired:
        raise SystemExit('Stopping the disposable simulator exceeded 90 seconds.') from None
    except subprocess.CalledProcessError as error:
        raise SystemExit(f'Stopping the disposable simulator failed with status {error.returncode}.') from None

if restart == 'restart':
    shutdown()

# First boot on a hosted runner can take longer because iOS migrates its data.
for attempt, timeout in enumerate((420, 240), start=1):
    attempt_log = log.with_name(log.stem + '-attempt-' + str(attempt) + log.suffix)
    status = 0
    with attempt_log.open('w') as output:
        try:
            result = subprocess.run(['xcrun', 'simctl', 'bootstatus', simulator, '-b'],
                                    stdout=output, stderr=subprocess.STDOUT, timeout=timeout)
            status = result.returncode
        except subprocess.TimeoutExpired:
            output.write(f'\nThe disposable simulator did not finish booting within {timeout} seconds.\n')
            status = 124
    boot_output = attempt_log.read_text(errors='replace')
    print(boot_output, end='', flush=True)
    with log.open('a') as combined:
        combined.write('Boot attempt ' + str(attempt) + '\n' + boot_output)
    # A zero process status does not override an explicit migration failure.
    if status == 0 and 'Data Migration Failed' not in boot_output:
        break
    if attempt == 2:
        raise SystemExit('The disposable simulator did not boot cleanly after one restart; refusing to run fixtures.')
    print('Restarting the disposable simulator after its failed first boot.', flush=True)
    shutdown()
PY
}
boot_disposable_simulator "$output_dir/simulator-boot.log"

# Each attempt owns its output directory and keeps its evidence on failure.
result_bundle="$output_dir/BrowserRuntime-$(date -u +%Y%m%dT%H%M%SZ).xcresult"
printf '%s\n' "$result_bundle" > "$output_dir/result-bundle-path.txt"
build_arguments=(
  -project "$project_root/DylanDownloader.xcodeproj" \
  -configuration Debug \
  -destination "platform=iOS Simulator,id=$simulator_id" \
  -destination-timeout 60 \
  -derivedDataPath "$output_dir/DerivedData" \
  -parallel-testing-enabled NO \
  -maximum-concurrent-test-simulator-destinations 1 \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= \
  'SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG DYLAN_PHOTOS_FIXTURE'
)
# Build both test products against the same Debug host before applying any
# fixture-only Info.plist values. Finish with the hosted suite so its test
# bundle is embedded in the exact app that both serial stages will launch.
: > "$output_dir/xcodebuild-browser-runtime.log"
set +e
xcodebuild "${build_arguments[@]}" -scheme PhotosPermissionUITests build-for-testing \
  2>&1 | tee "$output_dir/xcodebuild-photos-permission-build.log"
test_status=${PIPESTATUS[0]}
set -e
if [[ "$test_status" -eq 0 ]]; then
  set +e
  xcodebuild "${build_arguments[@]}" -scheme "$scheme" build-for-testing \
    2>&1 | tee "$output_dir/xcodebuild-browser-runtime.log"
  test_status=${PIPESTATUS[0]}
  set -e
fi
if [[ "$test_status" -eq 0 ]]; then
  # Only this disposable simulator test host receives read access. Production
  # bundles request add-only access and never read the user's Photos library.
  test_app="$output_dir/DerivedData/Build/Products/Debug-iphonesimulator/DylanDownloader.app"
  python3 - "$test_app/Info.plist" "$simulator_id" <<'PY'
from pathlib import Path
import plistlib
import sys
import uuid
path = Path(sys.argv[1])
simulator = str(uuid.UUID(sys.argv[2])).upper()
info = plistlib.loads(path.read_bytes())
info['NSPhotoLibraryUsageDescription'] = 'Read only synthetic test assets in this disposable simulator to verify original video and GIF bytes.'
info['DylanPhotosFixture'] = {'fixtureOnly': True, 'simulatorUDID': simulator}
path.write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_BINARY))
PY
  xcrun simctl install "$simulator_id" "$test_app"
  installed_app="$(xcrun simctl get_app_container "$simulator_id" app.dylan.downloader app)"
  python3 - "$installed_app" "$simulator_id" <<'PYINSTALLED'
from pathlib import Path
import plistlib
import sys
import uuid

app = Path(sys.argv[1])
info = plistlib.loads((app / 'Info.plist').read_bytes())
expected_fixture = {'fixtureOnly': True, 'simulatorUDID': str(uuid.UUID(sys.argv[2])).upper()}
if (info.get('CFBundleIdentifier') != 'app.dylan.downloader'
        or not info.get('NSPhotoLibraryUsageDescription')
        or not info.get('NSPhotoLibraryAddUsageDescription')
        or info.get('DylanPhotosFixture') != expected_fixture
        or not (app / 'PlugIns/BrowserRuntimeTests.xctest').is_dir()):
    raise SystemExit('The installed disposable fixture host is missing its expected identity, privacy purpose, simulator marker, or test bundle.')
print('Verified the installed disposable host and BrowserRuntimeTests bundle.')
PYINSTALLED
  # Only this freshly installed, not-yet-launched host receives full fixture
  # access. Grant both documented services explicitly; the test verifies the
  # actual PhotoKit authorization after Xcode launches the marked host.
  # Never grant while the host runs: changing Photos access can terminate it.
  python3 - "$simulator_id" "$output_dir/photos-fixture-permission.json" <<'PYPERMISSION'
from datetime import datetime, timezone
import json
from pathlib import Path
import subprocess
import sys
import uuid

simulator, record_name = sys.argv[1:]
uuid.UUID(simulator)
bundle = 'app.dylan.downloader'
results = []
for service in ('photos', 'photos-add'):
    try:
        result = subprocess.run(['xcrun', 'simctl', 'privacy', simulator, 'grant', service, bundle],
                                text=True, capture_output=True, timeout=20)
        code, diagnostic = result.returncode, result.stderr.strip()[:2000]
    except subprocess.TimeoutExpired:
        code, diagnostic = 124, 'The simulator permission command exceeded its 20-second bound.'
    results.append({'service': service, 'returnCode': code, 'diagnostic': diagnostic})
granted = all(result['returnCode'] == 0 for result in results)
Path(record_name).write_text(json.dumps({
    'fixtureOnly': True, 'recordedUTC': datetime.now(timezone.utc).isoformat(),
    'status': 'granted' if granted else 'grant-failed',
    'mode': 'before-launch-dual-service-grant', 'simulatorUDID': simulator,
    'bundleIdentifier': bundle, 'services': results,
}, indent=2) + '\n')
if not granted:
    failed = [result['service'] + ': ' + str(result['returnCode']) + ' ' + result['diagnostic']
              for result in results if result['returnCode'] != 0]
    raise SystemExit('The prelaunch Photos fixture permission grant failed: ' + '; '.join(failed))
print('Granted photos and photos-add fixture access before launching the marked test host.')
PYPERMISSION
  # Resolve full PhotoKit access through the actual system UI. This separate
  # one-test preparation cannot replace or inflate the required native suite.
  preparation_log="$output_dir/xcodebuild-photos-permission.log"
  for attempt in 1 2; do
    preparation_result="$output_dir/PhotosPermission-attempt-$attempt.xcresult"
    set +e
    xcodebuild "${build_arguments[@]}" -scheme PhotosPermissionUITests \
      -resultBundlePath "$preparation_result" \
      -test-timeouts-enabled YES -default-test-execution-time-allowance 240 \
      -maximum-test-execution-time-allowance 300 test-without-building \
      2>&1 | tee "$preparation_log"
    preparation_status=${PIPESTATUS[0]}
    set -e
    if [[ "$attempt" -eq 1 && "$preparation_status" -eq 65 ]] &&
        grep -Eq 'The Photos authorization UI did not resolve within its |testGrantFullPhotosAccessForDisposableFixture.*exceeded execution time allowance' "$preparation_log"; then
      mv "$preparation_log" "$output_dir/xcodebuild-photos-permission-attempt-1.log"
      printf '%s\n' 'Restarting the disposable simulator and retrying Photos permission preparation once.'
      boot_disposable_simulator "$output_dir/simulator-boot-photos-retry.log" restart
      continue
    fi
    break
  done
  set +e
  python3 scripts/verify_photos_permission.py "$output_dir" "$preparation_status"
  preparation_check_status=$?
  set -e
  if [[ "$preparation_status" -ne 0 ]]; then
    test_status="$preparation_status"
  elif [[ "$preparation_check_status" -ne 0 ]]; then
    test_status="$preparation_check_status"
  fi
fi
if [[ "$test_status" -eq 0 ]]; then
  set +e
  xcodebuild "${build_arguments[@]}" -scheme "$scheme" \
    -resultBundlePath "$result_bundle" \
    -test-timeouts-enabled YES -default-test-execution-time-allowance 120 \
    -maximum-test-execution-time-allowance 180 test-without-building 2>&1 | tee -a "$output_dir/xcodebuild-browser-runtime.log"
  test_status=${PIPESTATUS[0]}
  set -e
fi

if [[ "$test_status" -ne 0 ]]; then
  # Diagnostic only, scoped to this disposable simulator. A failed screenshot
  # must not hide the original test failure or alter any verification result.
  python3 - "$simulator_id" "$output_dir" <<'PYSCREENSHOT' || true
from pathlib import Path
import subprocess
import sys

simulator, output_name = sys.argv[1:]
output = Path(output_name)
with (output / 'native-test-failure-screenshot.log').open('w') as log:
    try:
        result = subprocess.run(['xcrun', 'simctl', 'io', simulator, 'screenshot',
                                 str(output / 'native-test-failure.png')],
                                stdout=log, stderr=subprocess.STDOUT, timeout=15)
        log.write('\nScreenshot command return code: ' + str(result.returncode) + '\n')
    except subprocess.TimeoutExpired:
        log.write('\nScreenshot capture exceeded its 15-second diagnostic bound.\n')
    except OSError as error:
        log.write('\nScreenshot capture failed: ' + str(error) + '\n')
PYSCREENSHOT
fi

python3 - "$output_dir/xcodebuild-browser-runtime.log" "$output_dir" "$test_status" "$scheme" <<'PY'
import hashlib
import json
from pathlib import Path
import re
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path('scripts').resolve()))
import source_manifest

log, out, status, scheme = Path(sys.argv[1]), Path(sys.argv[2]), int(sys.argv[3]), sys.argv[4]
text = log.read_text(errors='replace')
manifest = source_manifest.verify_manifest(out.parent / 'source-manifest.json')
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
    'artwork-google-redirect-recovery',
    'pixiv-animation-download',
    'pixiv-animation-transfer-policy',
    'pixiv-animation-redirects',
    'pixiv-animation-transfer-cancel',
    'artwork-google-text-input',
    'artwork-text-input-rejection',
    'artwork-browser-policy',
    'artwork-pixiv-gallery',
    'artwork-pixiv-ugoira',
    'artwork-pixiv-scan-rejection',
    'artwork-login-challenge-guard',
    'artwork-browser-exact-page',
    'artwork-joy-scoped-scan',
    'artwork-browser-cancellation',
    'artwork-browser-session',
    'artwork-share-recovery',
    'artwork-share-result',
    'artwork-main-browser-scanner',
    'artwork-main-browser-cancellation',
    'pixiv-ugoira-gif',
    'pixiv-ugoira-transparency',
    'pixiv-ugoira-invalid-archives',
    'pixiv-ugoira-resource-policy',
    'pixiv-ugoira-cancellation',
    'facebook-public-embed-photos',
    'x-fxembed-share-photos', 'x-vxtwitter-share-photos', 'facebook-reel-cover-policy', 'share-video-and-cover',
    'production-layout', 'deterministic-cancel-preserves-document',
    'safari-exact-post-parity', 'safari-gif-source', 'safari-reject-unowned',
    'safari-stream-only', 'safari-reel-cover-filter',
    'shared-url-input', 'shared-page-precedence', 'shared-input-invalid',
    'shared-input-cancel', 'shared-link-video-policy',
    'hls-vod-passthrough', 'hls-offset-bframes-passthrough', 'hls-variable-frame-timing', 'hls-parallel-cancel', 'app-unified-hls-photos',
    'youtube-paired-download', 'youtube-mobile-paired-download', 'youtube-app-share-photos', 'reddit-dash-download',
    'share-action-configuration', 'shared-mixed-representations',
    'shared-page-with-previews', 'shared-previews-rejected', 'shared-chrome-file-fallback',
    'share-video-and-gif', 'app-video-and-gif-retry', 'safari-repeat-finalization', 'x-gif-long-video', 'x-gif-resource-policy',
    'x-gif-conversion', 'x-gif-cancellation', 'x-gif-bounded-memory', 'x-gif-mid-conversion-cancel', 'x-gif-full-size-video',
    'x-gif-display-size',
    'share-background-reconciliation', 'share-background-gif-processing', 'share-background-wake-handoff',
    'share-background-processing-identifier', 'share-memory-warning-burst',
    'instagram-reel-metadata', 'instagram-reel-photos', 'instagram-story-safari', 'app-paste-and-navigation', 'instagram-full-frame-safari', 'photos-webp-full-frame', 'photos-avif-share-png', 'photos-png-conversion-policy',
    'share-batch-gif', 'share-batch-combined-retry', 'share-batch-gif-originals', 'share-batch-gif-cancel', 'app-batch-gif', 'share-batch-originals', 'share-batch-retry', 'share-batch-cancel', 'share-selected-auto-close', 'share-download-menus', 'share-auto-close-after-save', 'share-gif-photos-roundtrip', 'chrome-link-auth-browser', 'share-selection-stable-layout',
    'share-parallel-photo-batch', 'share-parallel-photo-cancel', 'audio-format-export', 'audio-cover-video',
    'shared-native-text-link', 'shared-native-text-precedence', 'shared-native-text-rejected',
    'shared-native-text-bounds', 'shared-native-text-cancellation',
    'share-transfer-recovery', 'share-direct-background-download', 'x-photo-original-transfer', 'share-extension-cancel', 'share-extension-retry', 'share-empty-close-complete', 'x-late-hls-source', 'x-poster-bound-master', 'x-resource-scope-reject', 'x-direct-source-minimal-read', 'x-container-poster-recovery', 'x-resource-failure-evidence', 'x-capture-empty-timeline', 'x-capture-hook-transparency', 'x-capture-scope-rejection', 'x-capture-bounds-navigation',
    'share-post-lookup-recovery', 'share-x-background-link', 'share-post-reopen', 'share-post-cancel', 'share-post-lookup-policy',
    'share-safari-page-handoff',
    'share-post-browser', 'share-post-browser-media', 'share-post-browser-ownership',
    'share-post-browser-recovery', 'share-post-browser-stop', 'share-post-browser-lifecycle',
    'share-post-browser-policy', 'owned-x-document-start-capture', 'owned-x-session-reset', 'owned-x-photo-scope',
    'x-source-precedence', 'x-lazy-player', 'x-post-ownership',
    'x-delayed-source', 'x-bounded-retry',
    'safari-discovery-recovery', 'safari-extension-installation', 'photos-save-ui-state',
    'generic-quality-choices', 'photos-gif-original', 'photos-video-original', 'photos-save-policy', 'share-post-details-formats',
    'app-local-video-gif',
    'photos-fixture-authorization',
}
if scheme == 'BrowserRuntimeDiagnostics':
    expected |= {'legacy-default-wk-x-baseline', 'production-https-control', 'production-reported-x-post',
                 'share-browser-live-x', 'youtube-live-audio-video'}
missing = sorted(expected - {r['label'] for r in reports})
driver_status = status if status else (1 if missing else 0)
test_summary = None
summary_error = None
try:
    test_summary = source_manifest.xctest_summary(text, source_manifest.XCTEST_COUNTS[scheme], 'native runtime')
except ValueError as error:
    summary_error = str(error)
    driver_status = driver_status or 1
(out / 'driver-summary.json').write_text(json.dumps({'runID': manifest['runID'], 'sourceTreeSHA256': manifest['sourceTreeSHA256'], 'logSHA256': hashlib.sha256(log.read_bytes()).hexdigest(), 'testSummary': test_summary, 'testSummaryError': summary_error, 'xcodebuildExitCode': status, 'driverExitCode': driver_status, 'photosAuthorizationMode': 'separate-real-system-permission-ui-preparation', 'scheme': scheme, 'reports': reports, 'missingReports': missing, 'note': 'Legacy WK baseline is diagnostic only; fixed production live probes assert document commit and visible body. Shared scanner, item-provider intake, and link policy checks use local fixtures, not a real Chrome or Safari extension host. Photos permission preparation is a separate one-test run and does not count toward this suite. No physical-device behavior is asserted.'}, indent=2) + '\n')
print('Browser runtime exit code:', status)
for report in reports:
    print(report['label'] + ': ' + str(report['outcome']))
if missing:
    print('Missing runtime evidence:', ', '.join(missing))
if summary_error:
    print(summary_error)
raise SystemExit(driver_status)
PY
exit "$test_status"
