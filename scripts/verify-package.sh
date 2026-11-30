#!/usr/bin/env bash
# Download the UniFi Network Debian package, check it against the SHA-256
# Ubiquiti publishes, and check that its control file matches what the
# Dockerfile builds: the same version, and a dependency on the Java major
# version the image installs (ARG JAVA_MAJOR in the Dockerfile). Nothing from
# the package is executed. The build downloads it again itself and BuildKit
# checks the same SHA-256 (ADD --checksum).
# Usage: verify-package.sh <url> <sha256> <version>
set -euo pipefail

url="$1"
sha256="$2"
version="$3"
here="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

curl -fsSL --retry 5 --retry-delay 10 -o "$work/unifi.deb" "$url"
echo "${sha256}  $work/unifi.deb" | sha256sum -c -

members="$(ar t "$work/unifi.deb")"
grep -qx 'debian-binary' <<<"$members" || { echo "not a Debian package" >&2; exit 1; }
control="$(grep -E '^control\.tar(\.(gz|xz|zst))?$' <<<"$members")"
grep -qE '^data\.tar\.(xz|gz)$' <<<"$members" || { echo "unexpected data archive in package: $members" >&2; exit 1; }

ar p "$work/unifi.deb" "$control" > "$work/control.tar"
tar -xOf "$work/control.tar" ./control > "$work/control"

pkg_version="$(sed -n 's/^Version: //p' "$work/control")"
case "$pkg_version" in
  "${version}"-*) ;;
  *) echo "package version ${pkg_version} does not match ${version}" >&2; exit 1 ;;
esac

java_major="$(sed -n 's/^ARG JAVA_MAJOR=\([0-9][0-9]*\)$/\1/p' "$here/Dockerfile")"
[ -n "$java_major" ] || { echo "ARG JAVA_MAJOR not found in Dockerfile" >&2; exit 1; }
# Depends is folded over several lines; join it before matching.
depends="$(awk '/^Depends:/ {d=1} d && /^[A-Z][A-Za-z-]*:/ && !/^Depends:/ {d=0} d' "$work/control" | tr '\n' ' ')"
if ! grep -qE "openjdk-${java_major}-jre-headless" <<<"$depends"; then
  echo "package wants a different Java than the image installs (openjdk-${java_major}):" >&2
  echo "$depends" >&2
  exit 1
fi

{
  echo "### UniFi Network ${pkg_version}"
  echo
  echo "Package checked against Ubiquiti's SHA-256 \`${sha256}\`; the image uses Java ${java_major}."
  echo
  echo '```'
  echo "$depends" | sed 's/  */ /g'
  echo '```'
} >> "${GITHUB_STEP_SUMMARY:-/dev/stdout}"
