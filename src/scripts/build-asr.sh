#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}/Vendor/ASR"
[[ "$(uname -m)" == arm64 ]] || exit 0
dest="$1"
shasum -a 256 -c SHA256SUMS
mkdir -p "$dest/Frameworks" "$dest/Helpers" "$dest/Resources/ASRLicenses"
cp lib/*.dylib "$dest/Frameworks/"
cp Licenses/* "$dest/Resources/ASRLicenses/"
for name in qwen sense tiny; do
    case "$name" in
        qwen) lib=libspeech.4 ;;
        sense) lib=libsherpa-onnx-c-api ;;
        tiny) lib=libtinyasr ;;
    esac
    clang -arch arm64 -mmacosx-version-min=15.0 -Os -fobjc-arc -framework Foundation -lz -Iinclude -D${(U)name}=1 worker.m \
        "lib/$lib.dylib" -Wl,-rpath,@executable_path/../Frameworks -o "$dest/Helpers/asr-$name"
done
for binary in "$dest"/Frameworks/*.dylib "$dest"/Helpers/asr-*; do
    codesign --force --sign "${2:--}" "$binary"
done
