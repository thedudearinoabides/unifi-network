#!/usr/bin/env bash
# Newest UniFi Network application release in the shape container-ci's image.yaml expects:
# version, tags, summary and build arguments, written to $GITHUB_OUTPUT
# (stdout when run by hand). See
# https://github.com/thedudearinoabides/container-ci#using-it
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# One output, single- or multi-line (heredoc form with a random delimiter).
emit() {
  local d
  d="EOF_$(od -An -N12 -tx1 /dev/urandom | tr -d ' \n')"
  printf '%s<<%s\n%s\n%s\n' "$1" "$d" "$2" "$d" >> "${GITHUB_OUTPUT:-/dev/stdout}"
}
# Value of key $2 in the outputs file $1 written by resolve-release.sh.
get() { sed -n "s/^$2=//p" "$1" | tail -n 1; }

GITHUB_OUTPUT="$work/out" bash "$here/resolve-release.sh" >/dev/null
version="$(get "$work/out" version)"
full="$(get "$work/out" full)"
file="$(get "$work/out" file)"
sha256="$(get "$work/out" sha256)"

# Download the package, check its SHA-256 and its control file before
# anything is built from it.
bash "$here/verify-package.sh" "$(get "$work/out" url)" "$sha256" "$version" >&2

emit version "$version"
emit tags "$(get "$work/out" minor) $(get "$work/out" major)"
emit summary "Package \`$file\` ($full), SHA-256 \`$sha256\`, verified."
emit build_args "UNIFI_VERSION=$version
UNIFI_VERSION_FULL=$full
UNIFI_DEB_FILE=$file
UNIFI_DEB_SHA256=$sha256"
