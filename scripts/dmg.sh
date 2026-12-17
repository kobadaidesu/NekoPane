#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

identity=${NEKOPANE_SIGN_IDENTITY:-}
profile=${NEKOPANE_NOTARY_PROFILE:-}
if [[ -n $profile && -z $identity ]]; then
    echo "Set NEKOPANE_SIGN_IDENTITY before requesting notarization." >&2
    exit 2
fi

scripts/build.sh
app=dist/NekoPane.app
version=$(plutil -extract CFBundleShortVersionString raw -o - "$app/Contents/Info.plist")
stem="NekoPane-$version"
work=$(mktemp -d "$PWD/dist/.archive.XXXXXX")
volume="$work/volume"
mounted=false
cleanup() {
    if [[ $mounted == true ]]; then hdiutil detach "$volume"; fi
    rm -rf "$work"
}
trap cleanup EXIT

notarize() {
    xcrun notarytool submit "$1" --keychain-profile "$profile" --wait
    xcrun stapler staple "$2"
    xcrun stapler validate "$2"
}

if [[ -n $profile ]]; then
    ditto -c -k --keepParent "$app" "$work/submit.zip"
    notarize "$work/submit.zip" "$app"
    spctl --assess --type execute "$app"
fi

ditto -c -k --keepParent "$app" "$work/$stem.zip"
ditto -x -k "$work/$stem.zip" "$work/extracted"
codesign --verify --strict --verbose "$work/extracted/NekoPane.app"

mkdir "$work/payload" "$volume"
ditto "$app" "$work/payload/NekoPane.app"
ln -s /Applications "$work/payload/Applications"
image="$work/$stem.dmg"
hdiutil create -volname NekoPane -srcfolder "$work/payload" -format UDZO -fs HFS+ "$image"
if [[ -n $identity ]]; then
    codesign --sign "$identity" --timestamp "$image"
    codesign --verify --verbose "$image"
fi
if [[ -n $profile ]]; then
    notarize "$image" "$image"
    spctl --assess --type open --context context:primary-signature "$image"
fi

hdiutil verify "$image"
hdiutil attach -readonly -nobrowse -mountpoint "$volume" "$image"
mounted=true
codesign --verify --strict --verbose "$volume/NekoPane.app"
cmp "$app/Contents/MacOS/NekoPane" "$volume/NekoPane.app/Contents/MacOS/NekoPane"
test "$(readlink "$volume/Applications")" = /Applications
hdiutil detach "$volume"
mounted=false

mv "$image" "$work/$stem.zip" dist/
cd dist
shasum -a 256 "$stem.dmg" "$stem.zip" > "$stem.sha256"
shasum -a 256 -c "$stem.sha256"
cat "$stem.sha256"
