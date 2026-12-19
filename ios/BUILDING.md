# Building Kimiko’s Downloader

## Requirements

Use macOS with full Xcode 26 or newer, the iPhoneOS SDK, an installed compatible iOS Simulator runtime, and Python 3. The app requires iOS 17. The embedded Safari video helper requires iOS 18. The build prepares and verifies the pinned native MP3 and Ogg Vorbis encoder framework.

From the repository root, run:

```sh
bash scripts/build-eas-native.sh
```

The manually started GitHub Actions workflow selects an installed Xcode/runtime and runs this same command. `DYLAN_SIMULATOR_RUNTIME_VERSION` and `DYLAN_SIMULATOR_DEVICE_NAME` select the disposable simulator. Defaults are iOS 26.1 and iPhone 16.

## Gate and outputs

The wrapper first verifies every copied native input against `native-copy-manifest.json`. The native script freezes a fresh source manifest, renders icon previews, runs portable tests, compiles simulator and unsigned device app and extension targets, then runs browser, transfer, Photos, and audio and video conversion fixtures. The run includes existing live X diagnostics and records Photos permission preparation separately.

All required tests must execute with no failures or skips. Native report fields, source hashes, current-run logs, embedded extension identities, compiled icons and arm64 IPA structure are checked. A failed stage emits diagnostics and does not stage a release IPA. Fresh run directories prevent stale reports from satisfying a new build.

Successful outputs:

- `eas-artifacts/KimikosDownloader-<version>-unsigned.ipa`
- `eas-artifacts/KimikosDownloader-<version>-verification.zip`

The IPA has an ad-hoc signature that declares the shared download container for the app and the Share extension. Install or update through AltStore to provision that container and sign for the device. Retain both embedded extensions. Verify the Share sheet’s background transfer and Photos import on a physical phone after installation.

## Local configuration checks

```sh
python3 ios/scripts/generate_project.py --check
python3 ios/scripts/validate_project.py
python3 scripts/stage-eas-artifacts.py --check-source
node --check ios/DylanDownloader/Resources/SafariMedia.js
```

These checks can run without Xcode and do not establish that the IPA builds or that native runtime tests pass. Set the app version and build number in `ios/scripts/generate_project.py` for each release. Regenerate the project and refresh both the native checksum list and wrapper copy manifest before building. Match the version and build in `app.json` and update the artifact paths in `.eas/build/native-ios.yml` when using the EAS wrapper.
