#!/usr/bin/env bash
# Ask Ubiquiti's firmware API for the newest UniFi Network application
# release (the Debian package, which is the same for every architecture) and
# print version, tags, download URL and SHA-256 as GitHub Actions outputs.
#
# Two queries are combined: the "latest" endpoint and the release listing.
# The "latest" answer for the Debian platform has been seen to lag behind the
# listing, so the highest version found in either one wins.
set -euo pipefail

BASE="https://fw-update.ubnt.com/api"
FILTER="filter=eq~~product~~unifi-controller&filter=eq~~channel~~release"
LATEST="${BASE}/firmware-latest?${FILTER}&filter=eq~~platform~~debian"
LISTING="${BASE}/firmware?${FILTER}&sort=-created&limit=100"

fetch() { curl -fsS --retry 5 --retry-delay 5 "$1"; }

entry="$(
  { fetch "$LATEST"; fetch "$LISTING"; } | jq -cs '
    [ .[]._embedded.firmware[]?
      | select(.product == "unifi-controller" and .channel == "release" and .platform == "debian") ]
    | sort_by(.version_major, .version_minor, .version_patch)
    | last // empty'
)"
[ -n "$entry" ] || { echo "no Debian release returned by the firmware API" >&2; exit 1; }

full="$(jq -r '.version // empty' <<<"$entry")"
full="${full#v}"
major="$(jq -r '.version_major // empty' <<<"$entry")"
minor="$(jq -r '.version_minor // empty' <<<"$entry")"
patch="$(jq -r '.version_patch // empty' <<<"$entry")"
url="$(jq -r '._links.data.href // empty' <<<"$entry")"
sha256="$(jq -r '.sha256_checksum // empty' <<<"$entry")"
size="$(jq -r '.file_size // empty' <<<"$entry")"
version="${major}.${minor}.${patch}"

# Refuse anything unexpected before it reaches a shell, a URL or a tag.
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "bad version: $version" >&2; exit 1; }
[[ "$full" =~ ^[0-9]+\.[0-9]+\.[0-9]+(\+[A-Za-z0-9._-]+)?$ ]] || { echo "bad full version: $full" >&2; exit 1; }
[ "${full%%+*}" = "$version" ] || { echo "version fields ($version) do not match version string ($full)" >&2; exit 1; }
prefix="https://fw-download.ubnt.com/data/unifi-controller/"
file="${url#"$prefix"}"
[ "${prefix}${file}" = "$url" ] || { echo "unexpected download URL: $url" >&2; exit 1; }
[[ "$file" =~ ^[0-9a-f]{4}-debian-${version//./\\.}-[0-9a-f-]{32,36}\.deb$ ]] || { echo "unexpected package file name: $file" >&2; exit 1; }
[[ "$sha256" =~ ^[0-9a-f]{64}$ ]] || { echo "missing or bad sha256: $sha256" >&2; exit 1; }
[[ "$size" =~ ^[0-9]+$ ]] || size=0

{
  echo "version=$version"
  echo "full=$full"
  echo "major=$major"
  echo "minor=${major}.${minor}"
  echo "url=$url"
  echo "file=$file"
  echo "sha256=$sha256"
  echo "size=$size"
} | tee -a "${GITHUB_OUTPUT:-/dev/stdout}"
