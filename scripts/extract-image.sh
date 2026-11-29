#!/usr/bin/env bash
# Pull the UniFi OS Server container image out of Ubiquiti's installer
# without running the installer, and write it as an OCI layout directory
# (image tag "base") that buildx can use as a named build context.
# Usage: extract-image.sh <installer.bin> <oci-layout-dir>
set -euo pipefail

installer="$1"
out="$2"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

cp "$installer" "$work/installer.bin"
( cd "$work" && binwalk --extract --quiet installer.bin >/dev/null )
# binwalk keeps the archive's stored modes, which can be unreadable
chmod -R u+rwX "$work"

mapfile -t tars < <(find "$work" -type f -name 'image.tar' -size +10M)
if [ "${#tars[@]}" -ne 1 ]; then
  echo "expected exactly one image.tar in the installer, found ${#tars[@]}" >&2
  find "$work" -maxdepth 4 -type f -size +10M -printf '%s %p\n' >&2 || true
  exit 1
fi
image_tar="${tars[0]}"
echo "found $(du -h "$image_tar" | cut -f1) image archive: ${image_tar#"$work"/}"

# image.tar is an OCI or docker archive written by podman save.
if tar -tf "$image_tar" | grep -qx 'oci-layout'; then
  src="oci-archive:$image_tar"
else
  src="docker-archive:$image_tar"
fi
rm -rf "$out"
skopeo copy --quiet "$src" "oci:$out:base"
skopeo inspect --format 'base image {{.Digest}} ({{.Os}}/{{.Architecture}}, {{len .Layers}} layers)' "oci:$out:base"
