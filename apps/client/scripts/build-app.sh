#!/bin/zsh
set -euo pipefail

script_dir="${0:A:h}"
project_dir="${script_dir:h}"
output_dir="${project_dir}/dist/Keymote.app"
if [[ "${KEYMOTE_BUILD_P6:-}" == "1" ]]; then
  output_dir="${project_dir}/../../.build/p6-client/Keymote.app"
fi

cd "$project_dir"
build_dir="${KEYMOTE_BUILD_DIR:-.build}"
swift build --scratch-path "$build_dir" -c release
rm -rf "$output_dir"
mkdir -p "$output_dir/Contents/MacOS" "$output_dir/Contents/Resources"
cp "$build_dir/release/Keymote" "$output_dir/Contents/MacOS/Keymote"
cp "Resources/Info.plist" "$output_dir/Contents/Info.plist"
for locale in en zh-Hans; do
    mkdir -p "$output_dir/Contents/Resources/$locale.lproj"
    cp "Resources/$locale.lproj/InfoPlist.strings" "$output_dir/Contents/Resources/$locale.lproj/"
done
cp "Resources/Keymote.icns" "$output_dir/Contents/Resources/Keymote.icns"
signing_identity="${KEYMOTE_SIGNING_IDENTITY:-${SRI_VIBE_SIGNING_IDENTITY:-}}"
if [[ -z "$signing_identity" ]]; then
  signing_identity="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Apple Development:.*\)"/\1/p' | head -n 1)"
fi
scripts/build-asr.sh "$output_dir/Contents" "${signing_identity:--}"
scripts/build-language.sh "$output_dir/Contents" "${signing_identity:--}"
if [[ "$signing_identity" == "-" ]]; then
  codesign --force --sign - "$output_dir"
  echo "Applied ad-hoc signature (local development)."
else
  if [[ -z "$signing_identity" ]]; then
    codesign --force --sign - "$output_dir"
    echo "Applied ad-hoc signature (no local signing identity found)."
  else
    codesign --force --sign "$signing_identity" "$output_dir"
    echo "Applied stable local signature: $signing_identity"
  fi
fi
codesign --verify --deep --strict "$output_dir"
echo "Built $output_dir"
