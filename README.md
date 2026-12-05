# UniFi Network application, hardened and minimal

A small multi-arch (linux/amd64, linux/arm64) container image of Ubiquiti's
**UniFi Network application** (the standalone controller, without UniFi OS),
built on native runners (no emulation) from Ubiquiti's official Debian
package, vulnerability-scanned, signed, and published to GHCR as
`ghcr.io/thedudearinoabides/unifi-network`.

It is a drop-in replacement for
[linuxserver/unifi-network-application](https://github.com/linuxserver/docker-unifi-network-application):
same `/config` layout, same `MONGO_*` and `MEM_*` variables, same ports.
MongoDB is not in the image; run it separately (for example `mongo:7.0`),
as with the linuxserver image.

This is an independent build. It is not affiliated with or supported by
Ubiquiti or linuxserver.io.

What makes it different from most UniFi Network images:

- runs as a non-root user by default (UID/GID 65532) and with any UID/GID you
  pass with `--user`; there is no `PUID`/`PGID`, no `chown` at start, and
  nothing that needs root;
- works with a read-only root filesystem, all capabilities dropped and
  `no-new-privileges`; only `/config` (and a `/tmp` tmpfs) are written to;
- contains Wolfi's base (busybox, glibc), a headless Java runtime, the few
  libraries Ubiquiti's native code needs, `tini`, OpenBSD `nc` (healthcheck)
  and the application itself,
  nothing else; Ubiquiti's init scripts, sudoers rules, systemd unit and
  local MongoDB wiring are left out;
- every build is checked against a real MongoDB 7.0, including a restart
  that must reuse the settings written on first start.

## How the image is made

The [build workflow](.github/workflows/build.yaml), which calls the shared
[container-ci](https://github.com/thedudearinoabides/container-ci) pipeline, runs on every push and
pull request, daily, and on demand:

1. Asks Ubiquiti's firmware API (`fw-update.ubnt.com`, product
   `unifi-controller`, platform `debian`, channel `release`) for the newest
   release. Version, download URL (must be on `fw-download.ubnt.com`) and
   SHA-256 are validated before use.
2. Downloads the package and checks it against that SHA-256, and checks its
   control file: the version must match, and the Java version it depends on
   must be the one the image installs (`ARG JAVA_MAJOR` in the
   [Dockerfile](Dockerfile)). A new Java requirement stops the build until the
   Dockerfile is updated.
3. Builds the [Dockerfile](Dockerfile): BuildKit downloads the package again
   and refuses it unless it matches the same SHA-256 (`ADD --checksum`). The
   package is unpacked, never installed, so none of its maintainer scripts
   run. The base is `cgr.dev/chainguard/wolfi-base` pinned by digest, with
   every pending Wolfi update applied.
4. **Fails the run if Trivy finds any fixable vulnerability rated MEDIUM or
   higher outside Ubiquiti's own files.** Ubiquiti's files (`/usr/lib/unifi`,
   listed in [.trivy-vendor-paths](.trivy-vendor-paths)) only change with a
   new UniFi Network release, so they do not block the build; they are still
   scanned, and every finding goes to the run summary, the Security tab and
   the report artifact. The Java runtime and everything else from Wolfi do
   block.
5. Starts a MongoDB 7.0 container with linuxserver's `init-mongo.sh`, runs
   the image exactly as shown under [Run](#run) (read-only, no capabilities,
   `no-new-privileges`, `--user 1000:1000`, empty `/config`, `MONGO_*`
   variables) and waits up to 10 minutes until `/status` on the inform port
   answers `"rc":"ok"` and `/status` on the HTTPS port reports `"up":true`
   (the check linuxserver uses). Then it stops the container, starts it again
   **without** any `MONGO_*` variable, waits again, and checks that
   `system.properties` was reused unchanged. A runtime report (processes and
   their user, listening sockets, setuid files, capabilities, a write test of
   the root filesystem, image size) goes to the run summary and artifact.
6. On `main` only, in a protected environment: pushes each architecture by
   digest with SLSA build provenance, an SPDX SBOM attestation and a signed
   vulnerability attestation, then creates the multi-arch manifest, tags it,
   and signs it with Sigstore (keyless, tied to this repository's workflow).

Each architecture builds on its own native GitHub runner (`ubuntu-24.04` and
`ubuntu-24.04-arm`). A failed run never touches the tags already published.
On the daily schedule, if the newest UniFi Network version is already
published, the published image is rescanned with the latest vulnerability
data instead of being rebuilt.

### Why Wolfi and not Alpine

The application is Java, but it ships native libraries built against glibc:
Ubiquiti's own WebRTC library (remote access) and systemd notifier in
`lib/native`, and the JNA, Snappy and libsodium binaries inside its jars.
Only the SQLite driver has a musl build. On Alpine these fail to load, so
the image uses Wolfi (glibc) with Wolfi's OpenJDK headless runtime.

The JNA, SQLite and Snappy libraries are unpacked from their jars at build
time and the application is pointed at them, and libsodium comes from Wolfi.
Otherwise Java would unpack them into `/tmp` at every start and load them
from there, which fails on a `--tmpfs /tmp` (Docker mounts it `noexec`).

## Tags

| Tag | Meaning |
|---|---|
| `latest` | newest UniFi Network release |
| `<major>` e.g. `10` | newest release in that major version |
| `<major>.<minor>` e.g. `10.6` | newest release in that minor version |
| `<version>` e.g. `10.6.109` | that release, rebuilt with Wolfi updates |
| `<version>-<yyyymmdd>` | immutable build of that day, for pinning and rollback |

Ubiquiti's full version string (for example `10.6.109+atag-10.6.109-36013`)
is in the image label `com.ui.unifi.version` and the `UNIFI_VERSION_FULL`
environment variable.

## Verify before running

The image signature:

```sh
cosign verify ghcr.io/thedudearinoabides/unifi-network:latest \
  --certificate-identity-regexp '^https://github\.com/thedudearinoabides/container-ci/\.github/workflows/image\.yaml@' \
  --certificate-github-workflow-repository thedudearinoabides/unifi-network \
  --certificate-github-workflow-ref refs/heads/main \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com
```

Build provenance (SLSA, from this repository's workflow on `main`), with the
GitHub CLI:

```sh
gh attestation verify oci://ghcr.io/thedudearinoabides/unifi-network:latest \
  --owner thedudearinoabides
```

The SBOM attestation (per architecture image):

```sh
gh attestation verify oci://ghcr.io/thedudearinoabides/unifi-network:latest \
  --owner thedudearinoabides --predicate-type https://spdx.dev/Document/v2.3
```

## Known vulnerabilities

Every image is scanned in full, including Ubiquiti's own files, and the
results are published so you can decide for yourself:

- each run's summary has a table of findings by severity, split into
  Ubiquiti's files and everything else;
- the repository's **Security** tab lists every finding;
- every published image carries a signed vulnerability attestation:

  ```sh
  cosign verify-attestation --type vuln \
    --certificate-identity-regexp '^https://github\.com/thedudearinoabides/container-ci/\.github/workflows/image\.yaml@' \
    --certificate-github-workflow-repository thedudearinoabides/unifi-network \
    --certificate-oidc-issuer https://token.actions.githubusercontent.com \
    ghcr.io/thedudearinoabides/unifi-network:latest | jq -r .payload | base64 -d | jq .predicate
  ```

Findings in Ubiquiti's files (mostly the third-party Java libraries bundled
in the package, such as Tomcat, Spring, Jackson or the AWS SDK) can only be
fixed by a new UniFi Network release, so they are reported but do not block a
build. Fixable findings anywhere else, including the Java runtime, do.

## Run

```sh
docker run -d --name unifi-network \
  --user 99:100 \
  --read-only \
  --cap-drop ALL \
  --security-opt no-new-privileges \
  --tmpfs /tmp \
  -e MONGO_HOST=unifi-db \
  -e MONGO_PORT=27017 \
  -e MONGO_USER=unifi \
  -e MONGO_PASS=change-me \
  -e MONGO_DBNAME=unifi \
  -e MONGO_AUTHSOURCE=admin \
  -e MEM_LIMIT=1024 \
  -e MEM_STARTUP=1024 \
  -p 8443:8443 -p 8080:8080 -p 3478:3478/udp -p 10001:10001/udp \
  -p 6789:6789 -p 8880:8880 -p 8843:8843 \
  -v /path/to/unifi/config:/config \
  --restart unless-stopped \
  ghcr.io/thedudearinoabides/unifi-network:latest
```

The `/config` directory on the host must be writable by the UID/GID given
with `--user`. The container must be able to reach MongoDB (`unifi-db` here,
for example on the same Docker network).

The same with Compose, including MongoDB set up the way linuxserver
documents it (`init-mongo.sh` from their README creates the `unifi` user on
the first start of an empty database):

```yaml
services:
  unifi-network:
    image: ghcr.io/thedudearinoabides/unifi-network:latest
    user: "99:100"
    read_only: true
    cap_drop: [ALL]
    security_opt: [no-new-privileges:true]
    tmpfs: [/tmp]
    environment:
      MONGO_HOST: unifi-db
      MONGO_PORT: "27017"
      MONGO_USER: unifi
      MONGO_PASS: change-me
      MONGO_DBNAME: unifi
      MONGO_AUTHSOURCE: admin
      MEM_LIMIT: "1024"
      MEM_STARTUP: "1024"
    ports:
      - "8443:8443"
      - "8080:8080"
      - "3478:3478/udp"
      - "10001:10001/udp"
      - "6789:6789"
      - "8880:8880"
      - "8843:8843"
    volumes:
      - /path/to/unifi/config:/config
    depends_on: [unifi-db]
    restart: unless-stopped

  unifi-db:
    image: mongo:7.0
    environment:
      MONGO_INITDB_ROOT_USERNAME: root
      MONGO_INITDB_ROOT_PASSWORD: change-me-too
      MONGO_USER: unifi
      MONGO_PASS: change-me
      MONGO_DBNAME: unifi
      MONGO_AUTHSOURCE: admin
    volumes:
      - /path/to/unifi/db:/data/db
      - /path/to/init-mongo.sh:/docker-entrypoint-initdb.d/init-mongo.sh:ro
    restart: unless-stopped
```

The image has a healthcheck: `unifi-network healthcheck` asks
`http://127.0.0.1:8080/status` (or the `unifi.http.port` set in
`system.properties`) and is healthy when it answers `"rc":"ok"`.

### Ports

| Port | Use |
|---|---|
| 8443 | web UI and API (HTTPS) |
| 8080 | device inform (devices must reach this one) |
| 3478/udp | STUN |
| 10001/udp | device discovery |
| 6789 | mobile speed test |
| 8880, 8843 | guest portal redirect (HTTP, HTTPS) |
| 1900/udp | optional: "Make controller discoverable on L2 network" |
| 5514/udp | optional: remote syslog from devices |

As with any UniFi Network container, set **Inform Host** (Settings, System,
Advanced) to an address devices can reach, or adopt with
`set-inform http://<host>:8080/inform`.

### Environment

| Variable | Default | Meaning |
|---|---|---|
| `MONGO_HOST` | none | MongoDB host; required on first start |
| `MONGO_PORT` | `27017` | MongoDB port |
| `MONGO_USER`, `MONGO_PASS` | none | MongoDB user and password (characters such as `@ : / ?` must be URL-encoded, as with linuxserver) |
| `MONGO_DBNAME` | `unifi` | database name; `<name>_stat` is used for statistics |
| `MONGO_AUTHSOURCE` | none | authentication database, for example `admin` |
| `MONGO_TLS` | `false` | `true` to connect to MongoDB with TLS |
| `MEM_LIMIT` | `1024` | Java maximum heap in MiB (`-Xmx`); `default` means 1024 |
| `MEM_STARTUP` | `1024` | Java initial heap in MiB (`-Xms`); capped at `MEM_LIMIT` |

The `MONGO_*` variables are only used when `/config/data/system.properties`
has no `db.mongo.uri` yet: on a fresh install the file is created, and an
existing file without database settings gets them appended. An existing
`db.mongo.uri` is never changed; edit `system.properties` to change it.

Java runs with the options Ubiquiti and linuxserver use (`-XX:+UseParallelGC`,
`-XX:+ExitOnOutOfMemoryError`, `-XX:+CrashOnOutOfMemoryError`, UTF-8,
headless, the `--add-opens` list from Ubiquiti's systemd unit,
`-Dlog4j2.formatMsgNoLookups=true`), under `tini` as PID 1 so `docker stop`
shuts it down cleanly.

### Moving from linuxserver/unifi-network-application

This image is a drop-in replacement:

1. Stop the linuxserver container.
2. Give its `/config` directory to the UID/GID you will run with, for example
   `chown -R 99:100 /path/to/unifi/config` (linuxserver's image runs as
   `PUID`/`PGID`, so it may already be right).
3. Start this image with the same `/config` volume, the same ports and the
   same MongoDB. The `MONGO_*` variables can stay or go: the existing
   `system.properties` already has the database settings and is used as is.

`/config/data` (`system.properties`, `keystore`, backups, firmware cache,
sites) and `/config/logs` are used exactly where linuxserver's image keeps
them. The application's own links are the same: `/usr/lib/unifi/data` and
`/usr/lib/unifi/logs` point into `/config`; `/usr/lib/unifi/run` points to
`/tmp/unifi` instead of `/run/unifi`, so the root filesystem can stay
read-only. Updating the application is done by pulling a newer tag, as with
linuxserver.

To go back, start the linuxserver image on the same `/config` again.

## Build it yourself

```sh
v=10.6.109
file=9f76-debian-10.6.109-4677f4e1-43c8-4302-ad07-de4a0af832c9.deb
sha=bbbd514b786c27bfc13c2e075e0ecd3b279dab12aa80077b4b351c3501662bf2
docker buildx build --platform linux/amd64 \
  --build-arg UNIFI_VERSION="$v" \
  --build-arg UNIFI_VERSION_FULL="$v" \
  --build-arg UNIFI_DEB_FILE="$file" \
  --build-arg UNIFI_DEB_SHA256="$sha" \
  -t unifi-network:"$v" --load .
```

`scripts/resolve-release.sh` prints the current values for these build
arguments from Ubiquiti's firmware API.
