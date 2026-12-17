#!/bin/bash
set -euo pipefail
[[ "$GITHUB_ACTIONS" == true && "$RUNNER_ENVIRONMENT" == github-hosted ]]
echo '1739f6018cb0623880868f8500850a1caedb00e01810cc0671a8833b53f823da  dist/old/NekoPane-0.1.1.zip' | shasum -a 256 -c
sw_vers
uname -m
app="$HOME/Applications/NekoPane.app"
support="$HOME/Library/Application Support/NekoPane"
[[ ! -e "$app" && ! -e /Applications/NekoPane.app && ! -e "$support" ]]
mkdir -p "$HOME/Applications"
ditto -x -k dist/NekoPane-Update-0.1.2.zip dist/check
updater="dist/check/NekoPane Update 0.1.2.app"
codesign --verify --deep --strict "$updater"
lipo "$updater/Contents/MacOS/Update" -verify_arch arm64 x86_64
ditto -x -k dist/old/NekoPane-0.1.1.zip "$HOME/Applications"
open "$app"
for i in {1..100}; do
    if [[ -s "$support/history.sqlite" ]]; then break; fi
    sleep 0.1
done
[[ -s "$support/history.sqlite" ]]
old=$(pgrep -x NekoPane)
echo "Running 0.1.1 pid $old"
echo "local history test" > "$support/marker"
before=$(stat -f %i "$support/history.sqlite")
"$updater/Contents/MacOS/Update"
! kill -0 "$old" 2>/dev/null || exit 1
[[ "$(plutil -extract CFBundleShortVersionString raw -o - "$app/Contents/Info.plist")" == 0.1.2 ]]
codesign --verify --strict "$app"
cmp "$app/Contents/MacOS/NekoPane" "$updater/Contents/Helpers/NekoPane.app/Contents/MacOS/NekoPane"
[[ $(stat -f %i "$support/history.sqlite") == "$before" && $(cat "$support/marker") == "local history test" ]]
ls "$HOME"/Applications/.NekoPane-*/NekoPane-0.1.1.backup/Contents/Info.plist
echo "PASS previous process exited, backup retained, same history database and exact 0.1.2 binary"
swift scripts/Install012/panel.swift
"$updater/Contents/MacOS/Update"
swift scripts/Install012/panel.swift
echo "PASS repeated execution with 0.1.2"
