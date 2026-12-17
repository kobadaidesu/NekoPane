#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

mkdir -p dist
work=$(mktemp -d "$PWD/dist/.build.XXXXXX")
cleanup() {
    if [[ -d "$work/previous.app" && ! -e dist/NekoPane.app ]]; then
        if ! mv "$work/previous.app" dist/NekoPane.app; then
            echo "Previous app retained in $work/previous.app" >&2
            return 1
        fi
    fi
    rm -rf "$work"
}
trap cleanup EXIT
app="$work/NekoPane.app"
exe="$app/Contents/MacOS/NekoPane"
resources="$app/Contents/Resources"
mkdir -p "$app/Contents/MacOS" "$resources"
plutil -lint Resources/Info.plist
cp Resources/Info.plist "$app/Contents/"
cp LICENSE "$resources/"

slices=()
for arch in arm64 x86_64; do
    args=(--scratch-path .build/distribution --arch "$arch" -c release)
    swift build "${args[@]}" --product NekoPane
    bin=$(swift build "${args[@]}" --show-bin-path)
    slices+=("$bin/NekoPane")
done
lipo -create "${slices[@]}" -output "$exe"
lipo "$exe" -verify_arch arm64 x86_64
"$exe" --export-icon-set "$work/NekoPane.iconset"
iconutil -c icns -o "$resources/NekoPane.icns" "$work/NekoPane.iconset"
strip -S "$exe"

if [[ -n ${NEKOPANE_SIGN_IDENTITY:-} ]]; then
    codesign --force --sign "$NEKOPANE_SIGN_IDENTITY" --timestamp --options runtime "$app"
else
    codesign --force --sign - "$app"
fi
codesign --verify --strict --verbose "$app"
if [[ -e dist/NekoPane.app ]]; then mv dist/NekoPane.app "$work/previous.app"; fi
mv "$app" dist/
echo 'Built dist/NekoPane.app'
