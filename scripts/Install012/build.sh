#!/bin/bash
set -euo pipefail
echo "7dc80b1101f18eabee23ff25b73dfe8b7e6ef56a7a933413676ecb39f6e74483  dist/new/NekoPane-0.1.2.zip" | shasum -a 256 -c
app="dist/NekoPane Update 0.1.2.app/Contents"
mkdir -p "$app"/{MacOS,Resources,Helpers}
ditto -x -k dist/new/NekoPane-0.1.2.zip "$app/Helpers"
payload="$app/Helpers/NekoPane.app"
codesign --verify --strict "$payload"
cp "$payload/Contents/Resources/NekoPane.icns" "$app/Resources/"
cp LICENSE "$app/Resources/"
plutil -create xml1 "$app/Info.plist"
function field() { plutil -insert "$1" -string "$2" "$app/Info.plist"; }
field CFBundleName "NekoPane Update 0.1.2"
field CFBundleDisplayName "NekoPane Update 0.1.2"
field CFBundleIdentifier "org.nekopane.OfflineUpdate012"
field CFBundlePackageType APPL
field CFBundleExecutable Update
field CFBundleShortVersionString 0.1.2
field CFBundleVersion 1
field CFBundleIconFile NekoPane.icns
field LSMinimumSystemVersion 14.0
plutil -insert LSUIElement -bool YES "$app/Info.plist"
for arch in arm64 x86_64; do
    xcrun swiftc -O -swift-version 5 -target "$arch-apple-macosx14.0" scripts/Install012/main.swift -o "dist/update-$arch"
done
lipo -create dist/update-{arm64,x86_64} -output "$app/MacOS/Update"
codesign --force --sign - "dist/NekoPane Update 0.1.2.app"
codesign --verify --deep --strict --verbose "dist/NekoPane Update 0.1.2.app"
ditto -c -k --keepParent "dist/NekoPane Update 0.1.2.app" dist/NekoPane-Update-0.1.2.zip
shasum -a 256 dist/NekoPane-Update-0.1.2.zip
