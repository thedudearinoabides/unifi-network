# UniFi OS Server for Docker

A multi-arch (linux/amd64, linux/arm64) Docker image of Ubiquiti's UniFi OS
Server, built every day on native runners (no emulation) from Ubiquiti's
official installer, vulnerability-scanned, and published to GHCR. Not
affiliated with or supported by Ubiquiti.

## How the image is made

The [build workflow](.github/workflows/build.yaml) runs daily (and on demand):

1. Asks Ubiquiti's firmware API (`fw-update.ubnt.com`) for the newest
   `unifi-os-server` release on the `release` channel.
2. Downloads the installer from `fw-download.ubnt.com` and checks it against the
   SHA-256 that the API publishes. The URL and version are validated first.
3. Extracts the container image from the installer with binwalk. **The
   installer is never executed.**
4. Builds a thin layer on top ([Dockerfile](Dockerfile)): pending Debian/Ubuntu
   security updates from the distro's own repositories, masked gettys, and a
   short [entrypoint](entrypoint.sh). Ubiquiti's software is not modified.
5. **Fails the run if Trivy finds any fixable vulnerability rated MEDIUM or
   higher outside Ubiquiti's own applications.** Ubiquiti's application
   files (listed in [.trivy-vendor-paths](.trivy-vendor-paths)) only change
   with a new UniFi OS Server release, so they do not block the build; they
   are still scanned, and every finding goes to the repository's Security tab
   and the run's report artifact.
6. Boots the image under systemd and waits for the web UI.
7. Pushes each architecture by digest with an SPDX SBOM attestation.

Each architecture builds on its own native GitHub runner (`ubuntu-24.04` and
`ubuntu-24.04-arm`), with no QEMU emulation. Only when both pass is the
multi-arch manifest tagged and signed with Sigstore (keyless, tied to this
repository's workflow). A failed run never touches the tags already published.

Builds are cached: the extracted base image is kept in the Actions cache under
the installer's SHA-256 (so the installer is only downloaded when Ubiquiti
ships a new one), and Buildx reuses layers through the GitHub Actions cache.
The security-update layer is always rebuilt so new fixes land every day.

## Known vulnerabilities

Every image is scanned in full, including Ubiquiti's own applications, and the
results are published so you can decide for yourself:

- each run's summary has a table of findings by severity, split into
  Ubiquiti's applications and everything else;
- the repository's **Security** tab lists every finding;
- every published image carries a signed vulnerability attestation:

  ```sh
  cosign verify-attestation --type vuln \
    --certificate-identity-regexp '^https://github.com/thedudearinoabides/unifi-os-server/' \
    --certificate-oidc-issuer https://token.actions.githubusercontent.com \
    ghcr.io/thedudearinoabides/unifi-os-server:latest | jq -r .payload | base64 -d | jq .predicate
  ```

Findings in Ubiquiti's applications (for example the libraries bundled in the
UniFi Network application) can only be fixed by Ubiquiti, so they are reported
but do not block a release. Fixable findings anywhere else do.

## Tags

| Tag | Meaning |
|---|---|
| `latest` | newest UniFi OS Server release, rebuilt daily |
| `<major>` e.g. `5` | newest release in that major version |
| `<version>` e.g. `5.1.42` | that release, rebuilt daily with distro security updates |
| `<version>-<yyyymmdd>` | immutable daily build, for pinning and rollback |

## Verify before running

```sh
cosign verify ghcr.io/thedudearinoabides/unifi-os-server:latest \
  --certificate-identity-regexp '^https://github.com/thedudearinoabides/unifi-os-server/\.github/workflows/build\.yaml@refs/heads/main$' \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com
```

## Run

```yaml
services:
  unifi-os-server:
    image: ghcr.io/thedudearinoabides/unifi-os-server:latest
    cgroup: host
    cap_add: [NET_RAW, NET_ADMIN]
    tmpfs:
      - /run:exec
      - /run/lock
      - /tmp:exec
      - /var/lib/journal
      - /var/opt/unifi/tmp:size=64m
    environment:
      UOS_SYSTEM_IP: 192.0.2.11   # address devices use to reach this server
    volumes:
      - /sys/fs/cgroup:/sys/fs/cgroup:rw
      - ./data/persistent:/persistent
      - ./data/var-log:/var/log
      - ./data/data:/data
      - ./data/srv:/srv
      - ./data/unifi:/var/lib/unifi
      - ./data/mongodb:/var/lib/mongodb
      - ./data/rabbitmq-ssl:/etc/rabbitmq/ssl
    restart: unless-stopped
```

Ports used: 443 (UI), 8080 (device inform), 3478/udp (STUN), 10003/udp
(discovery), 8444, 6789 (speed test), 5514/udp (remote syslog).

## Environment

| Variable | Required | Meaning |
|---|---|---|
| `UOS_SYSTEM_IP` | yes | IP or hostname UniFi devices use to reach the server |
| `UOS_UUID` | no | controller UUID; generated once and kept in `/data` if unset |
