# Build and distribute NekoPane

## Build the app on your Mac

Use Xcode 26 for Liquid Glass on macOS 26. The universal app supports Apple silicon and Intel Macs on macOS 14 or later. Install the client for your chosen service separately. See [service setup](../README.md#choose-an-ai).

Run these commands from the repository root.

```sh
scripts/build.sh
open dist/NekoPane.app
```

Look for the cat in the menu bar. The script builds both architectures in release mode, combines them with `lipo`, and signs the bundle ad hoc. Each build replaces `dist/NekoPane.app`.

## Check the distribution files

```sh
scripts/dmg.sh
cd dist
shasum -a 256 -c NekoPane-*.sha256
```

The script builds the app and creates a DMG, a ZIP, and a SHA-256 manifest for the version in [Info.plist](../Resources/Info.plist). It verifies the extracted ZIP and mounts the DMG read-only to check the app signature, executable, and Applications link.

The [Distribution workflow](../.github/workflows/distribution.yml) launches the app on Apple silicon, checks the menu bar activation policy, requests a clean quit and checks the empty SQLite database. It transfers the exact ZIP to an Intel Mac running macOS 15, checks the hashes and signature, and runs that slice. Where the desktop permits keyboard events, both hosts must show the panel on Option-Space and hide it on Escape. After a second invocation, Command-comma must replace the floating panel with a normal-level Settings window. Look for an explicit skip in the job log if event posting is unavailable.

[Both launches and all three shortcuts passed](https://github.com/kobadaidesu/NekoPane/actions/runs/50062212768) with event posting available on the [0.1.0 development build](https://github.com/kobadaidesu/NekoPane/commit/3385609f34f7026a0b0e9980a9669b840f8430f2). A separate diagnostic build on macOS 15.8.3 used Xcode 26.3 and Swift 6.2.4 to capture the fallback panel and the four settings tabs. All 18 English captures and 23 demo frames matched the [earlier Intel run](https://github.com/kobadaidesu/NekoPane/actions/runs/50052673809) pixel for pixel. macOS 14 is a deployment target and still needs a launch test.

The following SHA-256 digests identify the two archives from run `50062212768`. A rebuild can have different timestamps and signatures.

```text
b9e248220fab2408781a4b12d802ee677812438a995e6f69d12c4ffc150b6d11  NekoPane-0.1.0.dmg
5b747daa1c6d306bf608e982d563a3cc399b3106af559009e7e1cceedccf1b3d  NekoPane-0.1.0.zip
```

Download `NekoPane-universal-adhoc` from a workflow run within 14 days. GitHub requires sign-in to download artifacts.

Gatekeeper can block downloaded ad hoc builds. For local development, build from a trusted checkout. A checksum verifies file integrity. It cannot identify the publisher.

## Sign and notarize a public release

Use a trusted checkout on a Mac with a Developer ID Application certificate. Keep the private key and [notary credentials](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow) in Keychain. Never give signing credentials to a pull request workflow.

1. Set `CFBundleShortVersionString` to the release version in `X.Y.Z` format. Increment `CFBundleVersion`.
2. In a temporary shell, export `NEKOPANE_SIGN_IDENTITY` with the certificate name or fingerprint.
3. Export `NEKOPANE_NOTARY_PROFILE` with your `notarytool` Keychain profile name.
4. Run `scripts/dmg.sh`. With both variables set, the script uploads the app archive and the signed DMG to Apple. It staples each ticket and checks Gatekeeper acceptance.
5. Test the DMG and ZIP on a clean Mac. Publish the two files and their manifest under the matching `vX.Y.Z` release tag.

The scripts never create tags or GitHub releases. With only the identity set, the script signs the files and skips notarization.

## Generate a Homebrew cask

After publishing the signed and notarized DMG, run these commands from the repository root with the same DMG in `dist`.

```sh
version=$(plutil -extract CFBundleShortVersionString raw -o - Resources/Info.plist)
scripts/cask.sh "dist/NekoPane-$version.dmg" > dist/nekopane.rb
ruby -c dist/nekopane.rb
```

The generator checks the notarization ticket and Gatekeeper verdict. It writes the DMG's SHA-256 digest and release URL into `nekopane.rb`. Review the generated cask and test it in a [Homebrew tap](https://docs.brew.sh/How-to-Create-and-Maintain-a-Tap) before advertising an install command.
