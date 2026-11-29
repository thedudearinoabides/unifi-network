#!/usr/bin/env bash
# Ask Ubiquiti's firmware API for the newest UniFi OS Server release and
# print version, download URL and SHA-256 as GitHub Actions outputs.
set -euo pipefail

PLATFORM="${1:-linux-x64}"
API="https://fw-update.ubnt.com/api/firmware-latest?filter=eq~~product~~unifi-os-server&filter=eq~~platform~~${PLATFORM}&filter=eq~~channel~~release"

json="$(curl -fsS --retry 5 --retry-delay 5 "$API")"

count="$(jq '._embedded.firmware | length' <<<"$json")"
[ "$count" -ge 1 ] || { echo "no release returned by firmware API" >&2; exit 1; }

version="$(jq -r '._embedded.firmware[0].version // empty' <<<"$json" | sed 's/^v//')"
url="$(jq -r '._embedded.firmware[0]._links.data.href // empty' <<<"$json")"
sha256="$(jq -r '._embedded.firmware[0].sha256_checksum // empty' <<<"$json")"
size="$(jq -r '._embedded.firmware[0].file_size // empty' <<<"$json")"

# Refuse anything unexpected before it reaches a shell or a tag.
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "bad version: $version" >&2; exit 1; }
[[ "$url" =~ ^https://fw-download\.ubnt\.com/data/unifi-os-server/[A-Za-z0-9._-]+$ ]] || { echo "unexpected download URL: $url" >&2; exit 1; }
[[ "$sha256" =~ ^[0-9a-f]{64}$ ]] || { echo "missing or bad sha256: $sha256" >&2; exit 1; }

major="${version%%.*}"

{
  echo "version=$version"
  echo "major=$major"
  echo "url=$url"
  echo "sha256=$sha256"
  echo "size=$size"
} | tee -a "${GITHUB_OUTPUT:-/dev/stdout}"
