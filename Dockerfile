# UniFi OS Server, repackaged for Docker from Ubiquiti's official installer.
#
# BASE is the image extracted (unchanged) from the installer that CI downloads
# from fw-download.ubnt.com and verifies against Ubiquiti's published SHA-256.
# This layer only:
#   1. applies pending Debian/Ubuntu security updates from the distro's own
#      repositories (Ubiquiti's own apt sources are left out, so UniFi app
#      versions never change here),
#   2. masks console gettys, which have no TTY in a container,
#   3. adds a small, reviewed entrypoint.
ARG BASE=uosbase:extracted
FROM ${BASE}

ARG UOS_VERSION
ENV container=docker \
    UOS_VERSION=${UOS_VERSION}

# Changes every CI run so the security-update layer is never served stale
# from the build cache; the base image layers above it still are.
ARG APT_REFRESH=manual
RUN echo "apt refresh ${APT_REFRESH}" >/dev/null; \
    set -eu; \
    if command -v apt-get >/dev/null 2>&1; then \
      mkdir -p /tmp/apt-sources; \
      for f in /etc/apt/sources.list.d/*; do \
        [ -e "$f" ] || continue; \
        if ! grep -qE 'deb\.debian\.org|security\.debian\.org|archive\.ubuntu\.com|security\.ubuntu\.com' "$f"; then \
          mv "$f" /tmp/apt-sources/; \
        fi; \
      done; \
      apt-get update; \
      DEBIAN_FRONTEND=noninteractive apt-get -y \
        -o Dpkg::Options::=--force-confold -o Dpkg::Options::=--force-confdef \
        --no-install-recommends upgrade; \
      mv /tmp/apt-sources/* /etc/apt/sources.list.d/ 2>/dev/null || true; \
      rmdir /tmp/apt-sources; \
      apt-get clean; \
      rm -rf /var/lib/apt/lists/*; \
    fi; \
    for u in getty@.service serial-getty@.service console-getty.service getty.target; do \
      ln -sf /dev/null "/etc/systemd/system/$u"; \
    done

COPY --chmod=0755 entrypoint.sh /usr/local/sbin/uos-entrypoint

# Healthy once the UniFi OS web UI answers on the local HTTPS port.
HEALTHCHECK --interval=60s --timeout=10s --start-period=10m --retries=3 \
  CMD ["curl", "-fsk", "-o", "/dev/null", "https://127.0.0.1/"]

STOPSIGNAL SIGRTMIN+3
ENTRYPOINT ["/usr/local/sbin/uos-entrypoint"]
