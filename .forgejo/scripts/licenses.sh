# Besides gez's own, the licenses that ask to ship with what's built in: these
# in every build, the arguments' only in some. zlib, MIT-0 and public domain
# code (raylib, GLFW, clay, nanosvg, miniaudio, stb) doesn't ask to.
#
# Usage: . licenses.sh, then licenses <dir> [name...]
licenses() {
  dir="$1"
  shift
  mkdir -p "$dir/licenses"
  install -m644 LICENSE "$dir/LICENSE"
  for name in qoi raylib-zig roboto-mono sameboy zaudio zclay zig "$@"; do
    install -m644 "licenses/$name.txt" "$dir/licenses/$name.txt"
  done
}
