# Security policy

## Reporting a vulnerability

Please report security problems in this repository's build pipeline,
scripts or image configuration privately through GitHub's
[private vulnerability reporting](https://github.com/thedudearinoabides/unifi-os-server/security/advisories/new).
Do not open a public issue.

Vulnerabilities in UniFi OS Server itself (Ubiquiti's software inside the
image) must be reported to Ubiquiti through their
[bug bounty program](https://hackerone.com/ui); this project cannot fix them.

## What is scanned

- **Image:** every build and a daily rescan, with Trivy. Fixable MEDIUM or
  higher findings outside Ubiquiti's own applications block a release; all
  findings are published (run summary, Security tab, signed `vuln`
  attestation on every image).
- **Code:** every push and pull request: ShellCheck (shell scripts),
  Hadolint (Dockerfile), zizmor and CodeQL (GitHub Actions workflows), and
  Trivy (secrets, misconfiguration). Results are in the Security tab.
- **Practices:** OpenSSF Scorecard, published at scorecard.dev.

## Release integrity

Images are only built and pushed from `main`, by this repository's workflow,
in a protected environment. Every image is signed with Sigstore (keyless) and
carries an SBOM and a vulnerability attestation; see the README for
`cosign verify` commands.

## Runtime confinement

The image is meant to run with all capabilities dropped except the ten
listed in the README, a PID limit and no host networking. CI boots every
build that way. The README's "Hardening" section lists what was changed
in the image and what could not be done (non-root user, read-only root,
no-new-privileges) and why.
