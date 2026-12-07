#!/bin/sh
# Builds gez for Linux, Windows and the web at the version in build.zig.zon and
# writes the archives a release attaches to <out dir>, with their SHA256SUMS:
#
#   gez-<version>-x86_64-linux.tar.gz   bin/ and share/, to unpack into a prefix
#   gez-<version>-x86_64-windows.zip    the same layout, with gez.exe
#   gez-<version>-web.zip               the page, for any static host
#   gez-<version>-android.apk           for arm64 and x86_64 phones and tablets
#
# build.yml runs it too, so a broken build or archive shows up before a release.
#
# Usage: package.sh <out dir>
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

# Besides gez's own, the licenses that ask to ship with what's built in: these
# in every build, the arguments' only in some. zlib, MIT-0 and public domain
# code (raylib, GLFW, clay, nanosvg, miniaudio, stb) doesn't ask to.
licenses() {
  dir="$1"
  shift
  install -Dm644 LICENSE "$dir/LICENSE"
  for name in qoi raylib-zig roboto-mono sameboy zaudio zclay zig "$@"; do
    install -Dm644 "licenses/$name.txt" "$dir/licenses/$name.txt"
  done
}

# x86-64-v3 (AVX2) rather than the runner's own CPU, whose features would
# otherwise be built in.
cpu=x86_64_v3

# Both window systems, so it opens on X11 sessions too.
linux="gez-$version-x86_64-linux"
zig build -Doptimize=ReleaseSafe -Dcpu=$cpu -Dlinux-display=both --prefix "$stage/$linux"
install -Dm644 assets/gez.desktop "$stage/$linux/share/applications/gez.desktop"
for icon in assets/icons/gez-*.png; do
  size=$(basename "$icon" .png)
  install -Dm644 "$icon" "$stage/$linux/share/icons/hicolor/${size#gez-}/apps/gez.png"
done
licenses "$stage/$linux/share/doc/gez" zig-clap
tar -C "$stage" -czf "$out/$linux.tar.gz" "$linux"

windows="gez-$version-x86_64-windows"
zig build -Doptimize=ReleaseSafe -Dtarget=x86_64-windows -Dcpu=$cpu --prefix "$stage/$windows"
licenses "$stage/$windows/share/doc/gez" zig-clap mingw-w64 gdtoa
(cd "$stage" && zip -qr "$out/$windows.zip" "$windows")

web="gez-$version-web"
zig build -Doptimize=ReleaseSmall -Dtarget=wasm32-emscripten --prefix "$stage/web"
mv "$stage/web/web" "$stage/$web"
licenses "$stage/$web" emscripten musl
(cd "$stage" && zip -qr "$out/$web.zip" "$web")

android="gez-$version-android.apk"
(cd src/mobile/android && ./gradlew --console=plain assembleRelease)
cp src/mobile/android/build/outputs/apk/release/gez-release.apk "$out/$android"

(cd "$out" && sha256sum "$linux.tar.gz" "$windows.zip" "$web.zip" "$android" > SHA256SUMS)
cat "$out/SHA256SUMS"
