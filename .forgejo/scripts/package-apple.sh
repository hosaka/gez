#!/bin/sh
# Builds gez for Macs and iPhones at the version in build.zig.zon, on a Mac with
# Xcode, and writes the archives a release attaches to <out dir>, with their
# SHA256SUMS:
#
#   gez-<version>-macos.zip   gez.app, for Apple Silicon Macs
#   gez-<version>-ios.ipa     for iPhones and iPads, for SideStore or AltStore
#                             to sign with the player's own Apple ID
#
# Neither is signed by a developer.
#
# Usage: package-apple.sh <out dir>
set -eu

out="${1:?usage: $0 <out dir>}"
version=$(sed -n 's/^    \.version = "\(.*\)",$/\1/p' build.zig.zon)
if [ -z "$version" ]; then
  echo "No version in build.zig.zon" >&2
  exit 1
fi

mkdir -p "$out"
out=$(cd "$out" && pwd)
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT

. .forgejo/scripts/licenses.sh

macos="gez-$version-macos"
zig build -Doptimize=ReleaseSafe -Dtarget=aarch64-macos --prefix "$stage/macos"
app="$stage/$macos/gez.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m755 "$stage/macos/bin/gez" "$app/Contents/MacOS/gez"
sed "s/@VERSION@/$version/g" assets/macos/Info.plist > "$app/Contents/Info.plist"
install -m644 assets/macos/gez.icns "$app/Contents/Resources/gez.icns"
licenses "$app/Contents/Resources" zig-clap
# Ad hoc, which is no one's: without a seal over the whole app, macOS calls a
# downloaded one damaged, rather than from a developer it can't check.
codesign --force --sign - "$app"
codesign --verify --strict "$app"
(cd "$stage/$macos" && zip -qr "$out/$macos.zip" gez.app)

ios="gez-$version-ios.ipa"
xcodebuild -quiet -project src/mobile/ios/gez.xcodeproj -scheme gez -configuration Release \
  -destination generic/platform=iOS -derivedDataPath "$stage/xcode" CODE_SIGNING_ALLOWED=NO build
app="$stage/xcode/Build/Products/Release-iphoneos/gez.app"
app_version=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$app/Info.plist")
if [ "$app_version" != "$version" ]; then
  echo "The iOS app is $app_version, build.zig.zon $version" >&2
  exit 1
fi
mkdir "$stage/Payload"
cp -R "$app" "$stage/Payload/"
licenses "$stage/Payload/gez.app"
(cd "$stage" && zip -qr "$out/$ios" Payload)

(cd "$out" && shasum -a 256 "$macos.zip" "$ios" > SHA256SUMS)
cat "$out/SHA256SUMS"
