#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
[[ "$(uname -m)" == arm64 ]] || exit 0
dest="$1"
cache=.build/lm
archive=.local/dependencies/llama-b13833.zip
mkdir -p "$cache" "${archive:h}" "$dest/Frameworks" "$dest/Helpers" "$dest/Resources"
if [[ ! -f "$archive" ]]; then
  curl --retry 3 -fLsS https://github.com/ggml-org/llama.cpp/releases/download/b13833/llama-b13833-xcframework.zip -o "$archive.tmp"
  mv "$archive.tmp" "$archive"
fi
echo "621f627ddb207c8c8ae3bc4f4961f9bb71f042b84ba9a9988db602674b2b4a5d  $archive" | shasum -a 256 -c -
unzip -qo "$archive" '*macos*' -d "$cache"
fw="$cache/build-apple/llama.xcframework/macos-arm64_x86_64"
ditto --arch arm64 "$fw/llama.framework" "$dest/Frameworks/llama.framework"
cp Vendor/Language/LICENSE "$dest/Resources/llama.cpp-LICENSE.txt"
clang++ -arch arm64 -std=c++17 -mmacosx-version-min=15.0 -O3 -fobjc-arc -framework Foundation \
  -I"$fw/llama.framework/Headers" -F"$fw" -framework llama -Wl,-rpath,@executable_path/../Frameworks \
  Vendor/Language/worker.mm -o "$dest/Helpers/keymote-language"
codesign --force --sign "$2" "$dest/Frameworks/llama.framework"
codesign --force --sign "$2" "$dest/Helpers/keymote-language"
