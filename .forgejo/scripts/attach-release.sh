#!/bin/sh
# Attaches every file in <dist dir> to the published Forgejo release for <tag>,
# in place of any of the same name, and adds the dir's SHA256SUMS to the
# release's. release.yml's Mac job attaches the Apple builds this way, whenever
# the Mac gets to them.
#
# Usage: TOKEN=... attach-release.sh <tag> <dist dir>
set -eu

tag="${1:?usage: $0 <tag> <dist dir>}"
dist="${2:?missing dist dir}"
TOKEN="${TOKEN:?No token for Forgejo}"
repo="${GITHUB_REPOSITORY:-hosaka/gez}"
api="${GITHUB_SERVER_URL:-https://code.hosaka.cc}/api/v1/repos/$repo"

call() {
  curl -sS --fail-with-body --header "Authorization: token $TOKEN" "$@"
}

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT

release=$(call "$api/releases/tags/$tag") || {
  echo "$release" >&2
  exit 1
}
id=$(printf '%s' "$release" | jq -r .id)

asset_id() {
  printf '%s' "$release" | jq -r --arg name "$1" '.assets[] | select(.name == $name) | .id'
}

attach() {
  file="$1"
  asset="$2"
  old=$(asset_id "$asset")
  if [ -n "$old" ]; then
    call --request DELETE "$api/releases/$id/assets/$old" > /dev/null
  fi
  upload=$(call --request POST --form "attachment=@$file" "$api/releases/$id/assets?name=$asset") || {
    echo "$upload" >&2
    exit 1
  }
  echo "Attached $asset"
}

: > "$stage/released"
if [ -n "$(asset_id SHA256SUMS)" ]; then
  call --location "$(printf '%s' "$release" | jq -r '.assets[] | select(.name == "SHA256SUMS") | .browser_download_url')" > "$stage/released"
fi
# without the sums of what's attached again
awk 'NR == FNR { attached[$2]; next } !($2 in attached)' "$dist/SHA256SUMS" "$stage/released" > "$stage/SHA256SUMS"
cat "$dist/SHA256SUMS" >> "$stage/SHA256SUMS"

for file in "$dist"/*; do
  asset=$(basename "$file")
  if [ "$asset" != SHA256SUMS ]; then
    attach "$file" "$asset"
  fi
done
attach "$stage/SHA256SUMS" SHA256SUMS
cat "$stage/SHA256SUMS"
