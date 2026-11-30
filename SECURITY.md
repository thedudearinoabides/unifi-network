# Security policy

## Reporting a vulnerability

Please report security problems in this repository's build pipeline,
scripts or image configuration privately through GitHub's
[private vulnerability reporting](https://github.com/thedudearinoabides/unifi-network/security/advisories/new).
Do not open a public issue.

Vulnerabilities in the UniFi Network application itself (Ubiquiti's
software inside the image, including the libraries it bundles) must be
reported to Ubiquiti through their
[bug bounty program](https://hackerone.com/ui); this project cannot fix them.

## What is scanned

- **Image:** every build and a daily rescan, with Trivy. Fixable MEDIUM or
  higher findings outside Ubiquiti's own files (`/usr/lib/unifi`) block a
  release; that includes the Java runtime and every other Wolfi package. All
  findings are published (run summary, Security tab, signed `vuln`
  attestation on every image).
- **Code:** every push and pull request: ShellCheck (shell scripts),
  Hadolint (Dockerfile), zizmor and CodeQL (GitHub Actions workflows), and
  Trivy (secrets, misconfiguration). Results are in the Security tab.
- **Practices:** OpenSSF Scorecard, published at scorecard.dev.

## Release integrity

Ubiquiti's package is downloaded from `fw-download.ubnt.com` and checked
against the SHA-256 Ubiquiti publishes, both before the build and by BuildKit
inside it. It is unpacked, never installed, so no maintainer script runs.
Images are only built and pushed from `main`, by this repository's workflow,
in a protected environment. Every image is signed with Sigstore (keyless) and
carries SLSA build provenance, an SBOM and a vulnerability attestation; see
the README for `cosign verify` and `gh attestation verify` commands.

## Runtime confinement

The image runs as a non-root user (65532 by default, any UID/GID with
`--user`) and is meant to run with a read-only root filesystem, all
capabilities dropped and `no-new-privileges`, writing only to `/config` and a
`/tmp` tmpfs. CI runs every build that way against a real MongoDB and fails
if the application does not come up, if anything has a setuid or setgid bit,
or if a native library fails to load. MongoDB is not part of the image.
