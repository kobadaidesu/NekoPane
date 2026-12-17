#!/bin/bash
set -euo pipefail

if [[ $# != 1 || ! -f $1 || ! ${1##*/} =~ ^NekoPane-([0-9]+\.[0-9]+\.[0-9]+)\.dmg$ ]]; then
    echo "Usage: scripts/cask.sh dist/NekoPane-X.Y.Z.dmg" >&2
    exit 2
fi
version=${BASH_REMATCH[1]}
xcrun stapler validate "$1" >&2
spctl --assess --type open --context context:primary-signature "$1" >&2
hash=$(shasum -a 256 < "$1")
cat <<CASK
cask "nekopane" do
  version "$version"
  sha256 "${hash%% *}"

  url "https://github.com/kobadaidesu/NekoPane/releases/download/v#{version}/NekoPane-#{version}.dmg"
  name "NekoPane"
  desc "Keyboard-driven AI chat panel for macOS"
  homepage "https://github.com/kobadaidesu/NekoPane"

  depends_on macos: ">= :sonoma"

  app "NekoPane.app"

  caveats <<~EOS
    NekoPane requires the Codex CLI. To install it with Homebrew, run
      brew install --cask codex
  EOS
end
CASK
