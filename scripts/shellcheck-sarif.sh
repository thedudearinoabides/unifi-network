#!/usr/bin/env bash
# Convert ShellCheck's json1 output to SARIF 2.1.0 for GitHub code scanning.
# Usage: shellcheck-sarif.sh <shellcheck.json>
set -euo pipefail

jq '{
  "$schema": "https://json.schemastore.org/sarif-2.1.0.json",
  version: "2.1.0",
  runs: [{
    tool: { driver: {
      name: "ShellCheck",
      informationUri: "https://www.shellcheck.net",
      rules: ([.comments[] | {
        id: "SC\(.code)",
        name: "SC\(.code)",
        shortDescription: { text: "ShellCheck SC\(.code)" },
        helpUri: "https://www.shellcheck.net/wiki/SC\(.code)"
      }] | unique_by(.id))
    }},
    results: [.comments[] | {
      ruleId: "SC\(.code)",
      level: (if .level == "error" then "error" elif .level == "warning" then "warning" else "note" end),
      message: { text: .message },
      locations: [{ physicalLocation: {
        artifactLocation: { uri: .file },
        region: { startLine: .line, startColumn: .column, endLine: .endLine, endColumn: .endColumn }
      }}]
    }]
  }]
}' "$1"
