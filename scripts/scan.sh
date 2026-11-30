#!/usr/bin/env bash
# Vulnerability scan of an image with Trivy.
#
#   scan.sh report <image> <platform>
#       Full scan of everything, Ubiquiti's applications included. Writes
#       trivy.json, trivy.sarif, trivy.txt and vuln.cosign.json, and prints a
#       Markdown summary (for $GITHUB_STEP_SUMMARY).
#   scan.sh gate <image> <platform>
#       Exits non-zero if any fixable MEDIUM, HIGH or CRITICAL vulnerability
#       exists outside Ubiquiti's own applications (.trivy-vendor-paths).
set -euo pipefail

mode="$1"
image="$2"
platform="$3"
here="$(cd "$(dirname "$0")/.." && pwd)"

# Images loaded into the local Docker daemon are scanned from there; anything
# else (a registry reference) is pulled for the requested platform.
src=()
if docker image inspect "$image" >/dev/null 2>&1; then
  src=(--image-src docker)
else
  src=(--image-src remote --platform "$platform")
fi

case "$mode" in
  report)
    trivy image "${src[@]}" --scanners vuln --format json --output trivy.json "$image"
    trivy convert --format sarif --output trivy.sarif trivy.json
    trivy convert --format table --severity MEDIUM,HIGH,CRITICAL --output trivy.txt trivy.json
    trivy convert --format cosign-vuln --output vuln.cosign.json trivy.json
    bash "$here/scripts/scan-summary.sh" trivy.json "$here/.trivy-vendor-paths" "$platform"
    ;;
  gate)
    skip=()
    while read -r p; do
      case "$p" in ''|\#*) continue ;; esac
      skip+=(--skip-dirs "$p")
    done < "$here/.trivy-vendor-paths"
    trivy image "${src[@]}" \
      --scanners vuln \
      --severity MEDIUM,HIGH,CRITICAL \
      --ignore-unfixed \
      "${skip[@]}" \
      --exit-code 1 \
      --format table \
      "$image"
    ;;
  *)
    echo "usage: scan.sh report|gate <image> <platform>" >&2
    exit 2
    ;;
esac
