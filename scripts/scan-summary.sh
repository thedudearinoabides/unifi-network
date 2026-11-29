#!/usr/bin/env bash
# Markdown summary of a Trivy JSON report, split into Ubiquiti's own
# applications (paths in the vendor list, not gated) and everything else
# (gated when a fix exists).
# Usage: scan-summary.sh <trivy.json> <vendor-paths-file> <platform>
set -euo pipefail

report="$1"
vendor="$2"
platform="$3"

# vendor patterns -> one regex, matched against each finding's file path
regex="$(grep -vE '^\s*(#|$)' "$vendor" | sed -E 's#^/##; s#\*\*#@@#g; s#\*#[^/]*#g; s#@@#.*#g' | paste -sd'|' -)"

jq -r --arg re "^(${regex})" --arg platform "$platform" '
  [ .Results[]? as $r | $r.Vulnerabilities[]? |
    { sev: .Severity,
      fixed: ((.FixedVersion // "") != ""),
      vendor: (((.PkgPath // $r.Target) | ltrimstr("/")) | test($re)) } ] as $v
  | def n(f): [$v[] | select(f)] | length;
  "### Vulnerability scan, \($platform)",
  "",
  "| | Critical | High | Medium | Low | Fix available |",
  "|---|---:|---:|---:|---:|---:|",
  ( ["Ubiquiti applications (reported, do not block)", true],
    ["OS packages and this repo'"'"'s layer (block when fixable)", false]
    | . as [$label, $isv]
    | "| \($label) | \(n(.vendor == $isv and .sev == "CRITICAL")) | \(n(.vendor == $isv and .sev == "HIGH")) | \(n(.vendor == $isv and .sev == "MEDIUM")) | \(n(.vendor == $isv and .sev == "LOW")) | \(n(.vendor == $isv and .fixed and (.sev == "CRITICAL" or .sev == "HIGH" or .sev == "MEDIUM"))) |" ),
  "",
  "Full details: the Security tab, this run'"'"'s `trivy-report-*` artifact, and the signed `vuln` attestation on the image."
' "$report"
