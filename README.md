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
4. Builds on top of it ([Dockerfile](Dockerfile)): pending Debian security
   updates from Debian's own repositories, unused units masked, setuid bits
   and documentation removed (see [Hardening](#hardening)), and a short
   [entrypoint](entrypoint.sh); then flattens it all into one layer.
   Ubiquiti's software is not modified.
5. **Fails the run if Trivy finds any fixable vulnerability rated MEDIUM or
   higher outside Ubiquiti's own applications.** Ubiquiti's application
   files (listed in [.trivy-vendor-paths](.trivy-vendor-paths)) only change
   with a new UniFi OS Server release, so they do not block the build; they
   are still scanned, and every finding goes to the repository's Security tab
   and the run's report artifact.
6. Boots the image under systemd with the hardened runtime options below,
   waits for the web UI and the Network application, and checks that no
   unit failed and that sudo still works for UniFi's service accounts.
7. Pushes each architecture by digest with SLSA build provenance, an SPDX
   SBOM and a vulnerability scan attestation.

Each architecture builds on its own native GitHub runner (`ubuntu-24.04` and
`ubuntu-24.04-arm`), with no QEMU emulation. Only when both pass is the
multi-arch manifest tagged and signed with Sigstore (keyless, tied to this
repository's workflow). A failed run never touches the tags already published.

Builds are cached: the extracted base image is kept in the Actions cache under
the installer's SHA-256 (so the installer is only downloaded when Ubiquiti
ships a new one), and Buildx reuses layers through the GitHub Actions cache.
The security-update layer is always rebuilt so new fixes land every day.

## Hardening

UniFi OS Server is a whole systemd system with about twenty services, so it
cannot be turned into a minimal single-process container. What could be
done without changing Ubiquiti's software:

**In the image** ([Dockerfile](Dockerfile)):

- Pending Debian security updates are applied from Debian's own
  repositories on every build.
- Units with no purpose in a container are masked: console and serial
  gettys, the SNMP agent (it listened on UDP 161 and nothing in UniFi OS
  uses it), smartmontools, pstore, e2scrub, fstrim and the unattended apt
  timers (the image is rebuilt daily instead).
- setuid/setgid bits are removed from everything except `sudo` (chsh, chfn,
  chage, expiry, gpasswd, newgrp, passwd, su, mount, umount, ssh-agent,
  crontab, ssh-keysign, unix_chkpwd, the dbus launch helper).
- Documentation, man pages and non-English locales are removed (licence
  files are kept).
- Product metadata and the MongoDB unit alias are written at build time, so
  the entrypoint barely touches the image at start.
- Everything is flattened into one layer, so removed files are really gone
  instead of hidden under a whiteout.

**At runtime** (validated in CI on every build, see
[smoke-test.sh](scripts/smoke-test.sh)): all capabilities dropped, then only
`CHOWN DAC_OVERRIDE FOWNER SETUID SETGID SETPCAP KILL NET_BIND_SERVICE
NET_RAW NET_ADMIN` added back (the Dockerfile says why each one is needed),
a PID limit, and no host networking. `AUDIT_WRITE`, `FSETID`, `MKNOD`,
`SETFCAP` and `SYS_CHROOT`, which Docker grants by default, are not needed
(without `AUDIT_WRITE` sudo only logs that it cannot send an audit
message). The capability set was
found by booting the image with each capability removed in turn, then
checking boot, service restarts, a clean `docker stop` and sudo.

| | before | after |
|---|---|---|
| running services | 19 | 17 |
| setuid/setgid files | 16 | 1 (`sudo`) |
| UDP 161 (SNMP) listening | yes | no |
| capabilities of PID 1 | Docker default plus NET_ADMIN (15) | 10 |
| image layers | 13 | 1 |
| compressed size (amd64 / arm64) | 740.3 / 725.9 MiB | 740.5 / 726.3 MiB |

The size barely moves: almost all of it is Ubiquiti's applications and
their databases, and the documentation removed is offset by the daily
security updates.

**Could not be done**, and why:

- **Non-root `USER`.** systemd has to run as root PID 1; it then starts each
  UniFi service under its own unprivileged account (unifi, mongodb,
  postgres, rabbitmq, nginx, ...).
- **Read-only root filesystem.** unifi-core rewrites files under
  `/usr/share/unifi-core/app/node_modules` when it starts, the Postgres setup
  creates `/etc/postgresql/14`, and systemd-logind keeps state under
  `/var/lib`.
- **no-new-privileges.** Ubiquiti's `/etc/sudoers.d` gives NOPASSWD rules
  for specific commands to their service accounts (unifi-core, unifi,
  ulp-go, uid, ucs-agent, ucs-update, unifi-directory), and their services
  call sudo for backups and restores, updates, WireGuard and service
  restarts. With no-new-privileges sudo fails with "effective uid is not 0",
  which was seen in CI from the Network application. So `sudo` keeps its
  setuid bit and the flag is not set.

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

Build provenance (SLSA, from this repository's workflow on `main`) can also
be checked with the GitHub CLI:

```sh
gh attestation verify oci://ghcr.io/thedudearinoabides/unifi-os-server:latest \
  --owner thedudearinoabides
```

## Run

```yaml
services:
  unifi-os-server:
    image: ghcr.io/thedudearinoabides/unifi-os-server:latest
    cgroup: host
    cap_drop: [ALL]
    cap_add: [CHOWN, DAC_OVERRIDE, FOWNER, SETUID, SETGID, SETPCAP, KILL,
              NET_BIND_SERVICE, NET_RAW, NET_ADMIN]
    pids_limit: 4096
    ports:
      - "443:443"
      - "8080:8080"
      - "3478:3478/udp"
      - "10003:10003/udp"
      - "8444:8444"
      - "6789:6789"
      - "5514:5514/udp"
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

The same with `docker run`:

```sh
docker run -d --name unifi-os-server \
  --cgroupns=host -v /sys/fs/cgroup:/sys/fs/cgroup:rw \
  --cap-drop ALL \
  --cap-add CHOWN --cap-add DAC_OVERRIDE --cap-add FOWNER \
  --cap-add SETUID --cap-add SETGID --cap-add SETPCAP --cap-add KILL \
  --cap-add NET_BIND_SERVICE --cap-add NET_RAW --cap-add NET_ADMIN \
  --pids-limit 4096 \
  --tmpfs /run:exec --tmpfs /run/lock --tmpfs /tmp:exec \
  --tmpfs /var/lib/journal --tmpfs /var/opt/unifi/tmp:size=64m \
  -e UOS_SYSTEM_IP=192.0.2.11 \
  -v "$PWD/data/persistent:/persistent" -v "$PWD/data/var-log:/var/log" \
  -v "$PWD/data/data:/data" -v "$PWD/data/srv:/srv" \
  -v "$PWD/data/unifi:/var/lib/unifi" -v "$PWD/data/mongodb:/var/lib/mongodb" \
  -v "$PWD/data/rabbitmq-ssl:/etc/rabbitmq/ssl" \
  -p 443:443 -p 8080:8080 -p 3478:3478/udp -p 10003:10003/udp \
  -p 8444:8444 -p 6789:6789 -p 5514:5514/udp \
  --restart unless-stopped \
  ghcr.io/thedudearinoabides/unifi-os-server:latest
```

Do not add `--security-opt no-new-privileges`, `--read-only` or `--user`;
see [Hardening](#hardening) for why each breaks UniFi OS.

## Environment

| Variable | Required | Meaning |
|---|---|---|
| `UOS_SYSTEM_IP` | yes | IP or hostname UniFi devices use to reach the server |
| `UOS_UUID` | no | controller UUID; generated once and kept in `/data` if unset |
