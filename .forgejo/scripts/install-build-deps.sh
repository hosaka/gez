#!/bin/sh
# What the CI image lacks for package.sh: the headers and libraries raylib
# builds against for Wayland and X11, wayland-scanner, zip and jq for
# packaging and publishing, and zstd for actions/cache, which falls back to
# gzip without it. python3 for emscripten is already in it.
set -eu

apt-get update -qq
apt-get install -y -qq --no-install-recommends \
  jq \
  libgl-dev \
  libwayland-dev \
  libx11-dev \
  libxcursor-dev \
  libxi-dev \
  libxinerama-dev \
  libxkbcommon-dev \
  libxrandr-dev \
  zip \
  zstd
