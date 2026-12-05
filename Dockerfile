# UniFi Network application (the standalone controller) on Wolfi, minimal
# and hardened.
#
# The fetch stage downloads Ubiquiti's official Debian package from
# fw-download.ubnt.com and BuildKit checks it against the SHA-256 Ubiquiti
# publishes in its firmware API (CI passes file name and checksum as build
# args). The package is unpacked, never installed: no maintainer scripts run.
#
# Why Wolfi and not Alpine: the application ships native libraries built
# against glibc (WebRTC for remote access, the systemd notifier, and the JNA,
# Snappy and libsodium binaries inside its jars). They do not load on musl.
#
# MongoDB is not in the image; the application connects to an external one.
# The image runs as any non-root UID/GID (--user) with a read-only root
# filesystem; only /config and /tmp are written to.

FROM cgr.dev/chainguard/wolfi-base@sha256:cc7d4006ee760d035bbfb8475cabbed324d2ee400bfce8972742a318608d31fd AS fetch

SHELL ["/bin/ash", "-eo", "pipefail", "-c"]

ARG UNIFI_DEB_FILE
ARG UNIFI_DEB_SHA256
ARG TARGETARCH

ADD --checksum=sha256:${UNIFI_DEB_SHA256} https://fw-download.ubnt.com/data/unifi-controller/${UNIFI_DEB_FILE} /tmp/unifi.deb

# Kept from the package: /usr/lib/unifi (ace.jar, libraries, web UI, device
# database) and the native libraries for this architecture only. Dropped:
# init scripts, systemd unit, sudoers rules, logrotate and PAM files, the
# helper scripts (all for a host install with a local MongoDB) and conf/
# (the package's own postinst deletes it).
#
# The JNA, SQLite and Snappy native libraries are taken out of their jars
# here, so the application loads them from the image instead of unpacking
# them to /tmp at run time (a tmpfs /tmp is mounted noexec by default).
#
# data, logs and run are links, as in linuxserver's image: data and logs to
# /config, run (PID file, Tomcat work directory) to /tmp.
RUN set -eu; \
    apk add --no-cache 'binutils>=2.40' 'xz>=5.4' 'unzip>=6.0'; \
    case "${TARGETARCH}" in \
      amd64) arch=x86_64;  jna=linux-x86-64 ;; \
      arm64) arch=aarch64; jna=linux-aarch64 ;; \
      *) echo "unsupported architecture ${TARGETARCH}" >&2; exit 1 ;; \
    esac; \
    mkdir -p /tmp/deb /tmp/root /out/usr/lib /out/config; \
    data="$(ar t /tmp/unifi.deb | grep -E '^data\.tar\.(xz|gz)$')"; \
    ar x --output=/tmp/deb /tmp/unifi.deb "$data"; \
    case "$data" in \
      *.xz) xz -dc "/tmp/deb/$data" | tar -xf - -C /tmp/root ;; \
      *.gz) tar -xzf "/tmp/deb/$data" -C /tmp/root ;; \
    esac; \
    test -f /tmp/root/usr/lib/unifi/lib/ace.jar; \
    mv /tmp/root/usr/lib/unifi /out/usr/lib/unifi; \
    u=/out/usr/lib/unifi; \
    rm -rf "${u:?}/bin" "${u:?}/conf" "${u:?}/data" "${u:?}/logs" "${u:?}/run"; \
    test -d "$u/lib/native/Linux/$arch"; \
    find "$u/lib/native/Linux" -mindepth 1 -maxdepth 1 ! -name "$arch" -exec rm -rf {} +; \
    n="$u/lib/native/jar"; \
    mkdir -p "$n"; \
    for spec in "jna-*.jar:com/sun/jna/${jna}/libjnidispatch.so" \
                "sqlite-jdbc-*.jar:org/sqlite/native/Linux/${arch}/libsqlitejdbc.so" \
                "snappy-java-*.jar:org/xerial/snappy/native/Linux/${arch}/libsnappyjava.so"; do \
      jars="$(find "$u/lib/local" -maxdepth 1 -name "${spec%%:*}")"; \
      [ "$(echo "$jars" | grep -c .)" -eq 1 ] || { echo "expected one ${spec%%:*}, found: $jars" >&2; exit 1; }; \
      unzip -q -j -o "$jars" "${spec#*:}" -d "$n"; \
      test -s "$n/${spec##*/}"; \
    done; \
    chown -R 0:0 /out/usr; \
    chmod -R u=rwX,go=rX /out/usr; \
    ln -s /config/data "$u/data"; \
    ln -s /config/logs "$u/logs"; \
    ln -s /tmp/unifi "$u/run"; \
    chown 65532:65532 /out/config; \
    chmod 0750 /out/config

FROM cgr.dev/chainguard/wolfi-base@sha256:cc7d4006ee760d035bbfb8475cabbed324d2ee400bfce8972742a318608d31fd

# The Java major version the UniFi package depends on (its control file);
# CI refuses to build when the two disagree (scripts/verify-package.sh).
ARG JAVA_MAJOR=25
ARG UNIFI_VERSION
ARG UNIFI_VERSION_FULL
ENV JAVA_HOME=/usr/lib/jvm/java-${JAVA_MAJOR}-openjdk \
    HOME=/config \
    UNIFI_VERSION=${UNIFI_VERSION} \
    UNIFI_VERSION_FULL=${UNIFI_VERSION_FULL}

# Changes every CI run so the package layer is never served stale from the
# build cache and new Wolfi security fixes land on every build. Runtime
# packages: the headless Java runtime, the C++ runtime for Ubiquiti's
# WebRTC library, libsodium (lazysodium loads the system copy first),
# libsystemd (Ubiquiti's sd_notify library links it; without it the
# application logs an error at every start), tini as PID 1, and OpenBSD
# netcat for the healthcheck and the first-start wait for MongoDB (Wolfi's
# busybox has neither wget nor nc). The shell is busybox from wolfi-base.
# wolfi-base pins each package it ships to an exact version in
# /etc/apk/world, which turns "apk upgrade" into a no-op; the pins are
# dropped first so fixes published since the base image apply.
ARG APK_REFRESH=manual
RUN echo "apk refresh ${APK_REFRESH}" >/dev/null; \
    set -eu; \
    sed -i -E 's/[=<>~].*$//' /etc/apk/world; \
    apk upgrade --no-cache; \
    apk add --no-cache \
      "openjdk-${JAVA_MAJOR}-jre-headless~${JAVA_MAJOR}" \
      'libstdc++>=15' \
      'libgcc>=15' \
      'libsodium>=1.0.20' \
      'libsystemd>=257' \
      'tini>=0.19' \
      'netcat-openbsd>=1.2'; \
    rm -rf /var/cache/apk/* /usr/share/man /usr/share/doc; \
    "${JAVA_HOME}/bin/java" -version; \
    command -v tini

COPY --from=fetch /out/ /
COPY --chmod=0755 unifi-network.sh /usr/local/bin/unifi-network

USER 65532:65532
WORKDIR /config

# 8443 web UI and API, 8080 device inform, 3478/udp STUN, 10001/udp device
# discovery, 6789 mobile speed test, 8880/8843 guest portal (HTTP/HTTPS),
# 1900/udp L2 discovery ("Make controller discoverable on L2 network"),
# 5514/udp remote syslog from devices.
EXPOSE 8443 8080 3478/udp 10001/udp 6789 8880 8843 1900/udp 5514/udp
VOLUME ["/config"]

# Healthy once the inform port answers /status with "rc":"ok".
HEALTHCHECK --interval=60s --timeout=10s --start-period=5m --retries=3 \
  CMD ["/usr/local/bin/unifi-network", "healthcheck"]

ENTRYPOINT ["/usr/local/bin/unifi-network"]
