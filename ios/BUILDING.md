# Build Kimiko’s Downloader locally

This guide builds **0.1.14 / app build 15** from this native source folder. This revision's source freeze and current local and Apple validation must complete before release. The command below records the actual result of its complete Apple gate. A source folder alone does not establish that a build passed or contain an installable IPA.

## Requirements

- A Mac with **full Xcode**, including the iPhone and iOS Simulator SDKs and Icon Composer's command-line renderer. The EAS wrapper selects Xcode 26.1 with its iPhone SDK. Command Line Tools alone are insufficient.
- **Python 3**, available as `python3` in Terminal.
- An installed **iOS 26.1 Simulator runtime** and compatible **iPhone 16** device type for the default test configuration.
- Space for Xcode build products, a disposable simulator and test results.
- Internet access for the full gate's existing live browser diagnostics. These checks run locally but contact public test pages; they do not log in to an account.

The local native build uses the existing artwork and standard system/Xcode tools. It does not require CocoaPods, Homebrew, Node, an external package service or an Apple signing account. The surrounding EAS wrapper is a separate way to submit this same native gate to a Mac build service. Signing is a separate installation step.

Open Xcode once to finish its setup and install the required platform components. In Xcode's settings, select this full Xcode installation for Command Line Tools. Check the selected tools from Terminal:

```bash
xcode-select -p
xcodebuild -version
python3 --version
```

## Run the complete gate

Open Terminal in the source folder:

```bash
bash scripts/build-unsigned-ipa.sh
```

This is the complete build entrypoint. It requires all of the following before publishing a result:

1. Generated-project consistency, source metadata, privacy declarations and icon-source checks.
2. Six native icon renders: Default, Dark, Clear Light, Clear Dark, Tinted Light and Tinted Dark.
3. A separate **one-test Photos permission UI preparation**, then the `--live` native simulator suite with **75 expected tests**: 71 controlled tests and four live diagnostics. This candidate adds two fragment completeness/timing regression tests and one fresh-page handoff fixture to the 0.1.12 suite, and updates four existing recovery lifecycle cases for the system browser. The preparation test does not count toward or replace those 72 checks. The old Share-post WebKit readiness probe is a legacy diagnostic, not authentication evidence for the new system-browser route.
4. **131 expected portable tests** using Apple's Swift toolchain.
5. App and extension compilation for the simulator and the unsigned arm64 iPhone target.
6. Compiled-icon and IPA inspection, fresh test-evidence checks, source hashing and build-record generation.

Those numbers describe the required suite, not completed passing totals. A failed requirement stops the build. The scripts create and clean up their own disposable simulator; they do not reuse a personal simulator or its Photos library.

The Photos roundtrip fixtures need readback of their synthetic resources. The driver builds a simulator-only permission screen behind an explicit fixture compilation flag, marks the compiled Debug host with its exact simulator UUID, and uses a separate UI test to accept the real full-access Photos dialog. Both test stages share one prebuilt app and run serially. The original resource tests still require actual read/write and add-only authorization in the app process before comparing every saved byte. Production app and Share extension code request add-only Photos access; release inspection rejects both a read-library purpose declaration and simulator fixture markers.

## Simulator selection

The complete entrypoint defaults to **iOS 26.1 / iPhone 16**. To select another installed, compatible configuration, set both existing controls explicitly:

```bash
DYLAN_SIMULATOR_RUNTIME_VERSION=26.1 \
DYLAN_SIMULATOR_DEVICE_NAME='iPhone 16' \
bash scripts/build-unsigned-ipa.sh
```

Replace the values only with a runtime and device type installed in the selected Xcode environment. If the requested configuration is unavailable, the script stops rather than silently changing it. Changing the configuration does not waive any test or packaging check.

## Successful outputs and failed runs

A successful run publishes one new folder:

```text
dist/DylanDownloader-0.1.14-local-<unique-run>/
```

It contains the unsigned IPA, `build-record.json`, `SHA256SUMS` and `source-manifest.json`. The final folder is published only after the gate and evidence checks succeed. Preserve those files together so the app can be traced to the exact source and checks used to build it.

Fresh run logs and intermediate evidence are retained under:

```text
build/local-build.<unique>/
```

If the build fails, inspect the reported log path and the failed step. That attempt publishes no result folder. An older successful folder does not establish that a later source revision passed. Do not treat a partially compiled `.app` or temporary archive as a verified update.

Inside the successful output folder, verify the recorded checksums with:

```bash
shasum -a 256 -c SHA256SUMS
```

## Smaller development checks

These commands are useful during development, but neither replaces the complete entrypoint:

```bash
python3 scripts/generate_project.py --check
python3 scripts/validate_project.py
```

On a Mac, `bash scripts/verify.sh` runs the portable tests and simulator/device compilation. It does not by itself run all native fixtures, render every icon or publish a verified IPA. `bash scripts/test-browser-runtime.sh --live` runs the native diagnostic suite separately, without packaging an IPA.

An optional Linux portable run has **129 expected tests**. The candidate's 23 recorded portable-input files match the 0.1.12 baseline, so preparation checks that identity and retains its historical summary rather than claiming a new Linux run. The available historical raw log is truncated and does not match its originally recorded log hash; it cannot independently reconstruct the 129-test result. This does not waive any Apple gate: the complete build still executes **131 fresh portable tests**, including the Apple-only JavaScriptCore case. Linux does not build the iPhone app or verify Photos, AVFoundation remuxing, native Share UI, Apple icon rendering or IPA packaging. See [VERIFICATION.md](VERIFICATION.md) for evidence scope.

## Sign, install and check the phone

The output IPA is unsigned. Use your existing personal signing and installation method, and **retain the embedded Share extension**. An unsigned IPA cannot be installed simply by opening it in Safari. Keep the existing application identity when updating so its saved files remain available; avoid deleting the installed app first.

After a successful local gate and installation, check the actual device:

- Find the Kimiko entry in the browser's Share app row and enable it if necessary.
- Share the reported post directly from X. After public lookup cannot expose its file, choose **Open post in Apple’s browser**, use the standard browser Share button and choose Kimiko’s Downloader again. Confirm that the fresh save screen uses the current post and offers Photos/Files actions. Complete and inspect the downloaded media. The previous embedded browser loaded X's page but sign-in was rejected on the first attempt; neither this new browser nor the separate generic probe establishes account sign-in success. Do not repeatedly submit a login that X has rejected.
- Share a YouTube link and confirm either a supported direct source or an accurate unsupported/sign-in explanation; supported link intake alone does not establish support for every video.
- Share a supported post from Safari, confirm the selected source and complete a download with expected picture, audio and timing.
- Save a supported video/GIF to Photos, then check Files export and a Photos-permission denial/fallback.
- Verify filename, cancellation, a failed transfer followed by retry, and a fresh share after closing a failed panel. Check that the Share entry remains available and that existing downloads survived the update.

Simulator metadata and synthetic fixtures cannot establish that these physical-phone checks succeeded.
