#!/bin/bash
# Build the small on-device MP3 and Vorbis encoders from checked upstream source.
set -euo pipefail

ios_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
out="$ios_root/build/audio-codecs"
mode="${1:-}"
if [[ "$#" -gt 1 || ( -n "$mode" && "$mode" != "--host-test" ) ]]; then
    printf '%s\n' 'Usage: bash scripts/prepare-audio-codecs.sh [--host-test]' >&2
    exit 2
fi
if [[ -z "$mode" && "$(uname -s)" != Darwin ]]; then
    printf '%s\n' 'The iOS codec framework requires Xcode.' >&2
    exit 1
fi
mkdir -p "$out/sources"
log="$out/compile.log"
: > "$log"
scratch=""
cleanup() {
    local status=$?
    if [[ "$status" -ne 0 ]]; then
        printf '%s\n' 'Audio codec preparation failed.' >&2
        tail -n 55 "$log" >&2
    fi
    if [[ -n "$scratch" ]]; then rm -rf -- "$scratch"; fi
}
trap cleanup EXIT

archive() {
    local file="$out/sources/$1"
    if [[ ! -f "$file" ]]; then
        curl --fail --location --silent --show-error --retry 2 --max-time 60 "$2" --output "$file.part"
        mv "$file.part" "$file"
    fi
    printf '%s  %s\n' "$3" "$file" | shasum -a 256 --check >> "$log"
}

archive libogg-1.3.6.tar.gz https://downloads.xiph.org/releases/ogg/libogg-1.3.6.tar.gz \
    83e6704730683d004d20e21b8f7f55dcb3383cdf84c0daedf30bde175f774638
archive libvorbis-1.3.7.tar.gz https://downloads.xiph.org/releases/vorbis/libvorbis-1.3.7.tar.gz \
    0e982409a9c3fc82ee06e08205b1355e5c6aa4c36bca58146ef399621b0ce5ab
archive lame_3.100.orig.tar.gz https://deb.debian.org/debian/pool/main/l/lame/lame_3.100.orig.tar.gz \
    ddfe36cab873794038ae2c1210557ad34857a4b6bdc515785d1da9e175b1da1e

scratch="$(mktemp -d /tmp/kimiko-codecs.XXXXXX)"
build() {
    local name="$1" compiler="$2" flags="$3" host="$4" sdk="$5"
    printf 'Preparing audio encoders for %s.\n' "$name"
    local area="$scratch/$name" installed="$scratch/$name/installed"
    set --
    if [[ -n "$host" ]]; then
        local build_arch
        build_arch="$(uname -m)"
        if [[ "$build_arch" == arm64 ]]; then build_arch=aarch64; fi
        set -- "--build=$build_arch-apple-darwin$(uname -r)" "--host=$host"
    fi
    mkdir -p "$area" "$installed"
    local package
    for package in libogg-1.3.6.tar.gz libvorbis-1.3.7.tar.gz lame_3.100.orig.tar.gz; do
        tar -xzf "$out/sources/$package" -C "$area"
    done
    for package in libogg-1.3.6 libvorbis-1.3.7 lame-3.100; do
        (
            cd "$area/$package"
            case "$package" in
                libvorbis-*)
                    set -- "$@" "--with-ogg=$installed" --disable-oggtest
                    if [[ -n "$sdk" ]]; then
                        # Vorbis 1.3.7 adds an obsolete Darwin linker switch.
                        sed 's/ -force_cpusubtype_ALL//g' configure > configure.ios
                        mv configure.ios configure
                        chmod +x configure
                    fi
                    ;;
                lame-*)
                    set -- "$@" --disable-frontend --disable-decoder --disable-nasm
                    if [[ -n "$sdk" ]]; then
                        # The iOS SDK provides standard C headers and memcpy.
                        # A desktop runtime probe cannot test an iOS executable.
                        export ac_cv_header_stdc=yes ac_cv_func_memcpy=yes
                    fi
                    ;;
            esac
            CC="$compiler" CFLAGS="$flags -O2 -fPIC" CPPFLAGS="-I$installed/include" \
                LDFLAGS="$flags -L$installed/lib" PKG_CONFIG_PATH="$installed/lib/pkgconfig" \
                ./configure "--prefix=$installed" --disable-shared --enable-static "$@" || {
                    if [[ -f config.log ]]; then
                        rg 'error:|failed to compile' config.log || true
                    fi
                    exit 1
                }
            case "$package" in
                libvorbis-*)
                    make -C lib -j 4 install-libLTLIBRARIES
                    make -C include install
                    ;;
                lame-*)
                    make -C libmp3lame -j 4
                    make -C libmp3lame install
                    make -C include install
                    ;;
                *)
                    make -j 4
                    make install
                    ;;
            esac
        ) >> "$log" 2>&1
    done
    local shim="$ios_root/AudioCodecs/KimikoAudioCodecs.c"
    local libraries=("$installed/lib/libmp3lame.a" "$installed/lib/libvorbisenc.a" "$installed/lib/libvorbis.a" "$installed/lib/libogg.a")
    if [[ -z "$sdk" ]]; then
        "$compiler" -O2 -Wall -Wextra -Werror -fPIC -shared -I "$installed/include" "$shim" "${libraries[@]}" -lm \
            -o "$out/libKimikoAudioCodecs.so"
    else
        # flags contains the SDK path and the SDK/architecture switches.
        # shellcheck disable=SC2086
        "$compiler" $flags -O2 -Wall -Wextra -Werror -fapplication-extension -dynamiclib \
            -Wl,-install_name,@rpath/KimikoAudioCodecs.framework/KimikoAudioCodecs -Wl,-dead_strip \
            -I "$installed/include" "$shim" "${libraries[@]}" -lm -o "$area/KimikoAudioCodecs"
    fi
}

if [[ "$mode" == "--host-test" ]]; then
    build host "$(command -v cc)" "" "" ""
    printf '%s\n' "Built the portable encoder fixture library."
    exit 0
fi

for sdk in iphoneos iphonesimulator; do
    sdkroot="$(xcrun --sdk "$sdk" --show-sdk-path)"
    compiler="$(xcrun --sdk "$sdk" --find clang)"
    archs=(arm64)
    target_suffix=""
    supported_platform=iPhoneOS
    if [[ "$sdk" == iphonesimulator ]]; then
        archs+=(x86_64)
        target_suffix="-simulator"
        supported_platform=iPhoneSimulator
    fi
    slices=()
    for arch in "${archs[@]}"; do
        host_arch="$arch"
        if [[ "$arch" == arm64 ]]; then host_arch=aarch64; fi
        name="$sdk-$arch"
        build "$name" "$compiler" "-target $arch-apple-ios17.0$target_suffix -isysroot $sdkroot" "$host_arch-apple-darwin" "$sdk"
        slices+=("$scratch/$name/KimikoAudioCodecs")
    done
    framework="$out/$sdk/KimikoAudioCodecs.framework"
    mkdir -p "$framework/Headers" "$framework/Modules"
    if [[ "${#slices[@]}" -eq 1 ]]; then
        cp "${slices[0]}" "$framework/KimikoAudioCodecs"
    else
        xcrun lipo -create "${slices[@]}" -output "$framework/KimikoAudioCodecs"
    fi
    cp "$ios_root/AudioCodecs/KimikoAudioCodecs.h" "$framework/Headers/"
    printf '%s\n' 'framework module KimikoAudioCodecs { umbrella header "KimikoAudioCodecs.h" export * }' \
        > "$framework/Modules/module.modulemap"
    python3 - "$framework/Info.plist" "$supported_platform" <<'PY'
import plistlib
import sys
with open(sys.argv[1], "wb") as stream:
    plistlib.dump({"CFBundleIdentifier": "app.dylan.downloader.audio-codecs", "CFBundleName": "KimikoAudioCodecs",
                  "CFBundleExecutable": "KimikoAudioCodecs", "CFBundlePackageType": "FMWK",
                  "CFBundleVersion": "1", "CFBundleShortVersionString": "1.0", "MinimumOSVersion": "17.0",
                  "CFBundleSupportedPlatforms": [sys.argv[2]]}, stream)
PY
    license_source="$scratch/$sdk-arm64"
    cat "$ios_root/AudioCodecs/NOTICE.txt" "$license_source/lame-3.100/COPYING" \
        "$license_source/libogg-1.3.6/COPYING" "$license_source/libvorbis-1.3.7/COPYING" > "$framework/LICENSES.txt"
done
xcframework="$out/KimikoAudioCodecs.xcframework"
xcrun xcodebuild -create-xcframework \
    -framework "$out/iphoneos/KimikoAudioCodecs.framework" \
    -framework "$out/iphonesimulator/KimikoAudioCodecs.framework" \
    -output "$scratch/KimikoAudioCodecs.xcframework" >> "$log" 2>&1
if [[ -d "$xcframework" ]]; then rm -rf -- "$xcframework"; fi
mv "$scratch/KimikoAudioCodecs.xcframework" "$xcframework"
printf '%s\n' 'Checked iPhone and simulator audio encoder frameworks are ready.'
