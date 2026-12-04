#!/bin/sh
# The key the Zig cache is saved under: the dependencies, Zig and the flags
# package.sh builds with, but not gez's own version, which every release bumps.
set -eu

sed '/^    \.version = /d' build.zig.zon | cat - mise.ci.toml .forgejo/scripts/package.sh | sha256sum | cut -c1-16
