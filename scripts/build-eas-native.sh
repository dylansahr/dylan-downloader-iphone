#!/bin/bash
# Run the unchanged native gate. Publish wrapper artifacts only after success.
set -euo pipefail

wrapper_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$wrapper_root"
if [[ "$#" -ne 0 ]]; then
  printf '%s\n' 'Usage: bash scripts/build-eas-native.sh' >&2
  exit 2
fi
if [[ "$(uname -s)" != "Darwin" ]]; then
  printf '%s\n' 'The native EAS gate requires macOS and full Xcode. No artifacts were staged.' >&2
  exit 1
fi
command -v python3 >/dev/null || { printf '%s\n' 'Python 3 is required.' >&2; exit 1; }
python3 scripts/stage-eas-artifacts.py --check-source
python3 - "$wrapper_root" <<'PY'
from pathlib import Path
import sys
root = Path(sys.argv[1])
for name in ('eas-artifacts', 'eas-build.log'):
    path = root / name
    if path.exists() or path.is_symlink():
        raise SystemExit('This wrapper requires a fresh archive; existing output: ' + name)
for name in ('build', 'dist'):
    path = root / 'ios' / name
    if path.is_symlink() or (path.exists() and (not path.is_dir() or any(path.iterdir()))):
        raise SystemExit('This wrapper requires a fresh archive; existing native output: ios/' + name)
PY

export DYLAN_SIMULATOR_RUNTIME_VERSION="${DYLAN_SIMULATOR_RUNTIME_VERSION:-26.1}"
export DYLAN_SIMULATOR_DEVICE_NAME="${DYLAN_SIMULATOR_DEVICE_NAME:-iPhone 16}"
(
  cd "$wrapper_root/ios"
  bash scripts/build-unsigned-ipa.sh
) 2>&1 | tee "$wrapper_root/eas-build.log"

python3 scripts/stage-eas-artifacts.py
printf '%s\n' 'The full native gate passed and verified artifacts are ready for the configured upload steps.'
