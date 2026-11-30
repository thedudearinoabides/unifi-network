# UniFi OS Server, repackaged for Docker from Ubiquiti's official installer.
#
# BASE is the image extracted (unchanged) from the installer that CI downloads
# from fw-download.ubnt.com and verifies against Ubiquiti's published SHA-256.
# On top of it this file only:
#   1. applies pending Debian security updates from Debian's own repositories
#      (Ubiquiti's apt sources are left out, so UniFi app versions never
#      change here),
#   2. hardens the system without touching UniFi's own services: masks units
#      that have no purpose in a container, removes setuid/setgid bits that
#      nothing in UniFi OS uses, and drops documentation and extra locales,
#   3. adds a small, reviewed entrypoint,
#   4. flattens everything into one layer, so removed files really leave the
#      image instead of hiding in a lower layer.
ARG BASE=uosbase:extracted
FROM ${BASE} AS hardened

# Changes every CI run so the security-update layer is never served stale
# from the build cache; the base image layers above it still are.
ARG APT_REFRESH=manual
RUN echo "apt refresh ${APT_REFRESH}" >/dev/null; \
    set -eu; \
    mkdir -p /tmp/apt-sources; \
    for f in /etc/apt/sources.list.d/*; do \
      [ -e "$f" ] || continue; \
      if ! grep -qE 'deb\.debian\.org|security\.debian\.org' "$f"; then \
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
    rm -rf /var/lib/apt/lists/* /var/cache/apt/*.bin

# Units with no purpose in a container: console gettys (no TTY), SNMP agent
# (listens on UDP 161, unused by UniFi OS), disk maintenance (no block
# devices), and unattended apt runs (the image is rebuilt instead).
RUN set -eu; \
    for u in getty@.service serial-getty@.service console-getty.service getty.target \
             snmpd.service smartmontools.service systemd-pstore.service \
             e2scrub_reap.service e2scrub_all.timer fstrim.timer \
             apt-daily.timer apt-daily-upgrade.timer; do \
      ln -sf /dev/null "/etc/systemd/system/$u"; \
    done

# setuid/setgid: every UniFi service is started by systemd as root and drops
# to its own user itself, so these helpers are never needed. dbus system bus
# activation goes through systemd here, so the dbus launch helper is unused.
# sudo keeps its bit: Ubiquiti's /etc/sudoers.d gives NOPASSWD rules for
# specific commands to their service accounts (unifi-core, unifi, ulp-go,
# uid, ucs-agent, ucs-update, unifi-directory), and their services call
# sudo for backup/restore, updates, WireGuard and service restarts. For the
# same reason the container cannot run with no-new-privileges. The check
# below only strips sudo if a future release ships no such rules.
RUN set -eu; \
    for f in /usr/bin/chsh /usr/bin/chfn /usr/bin/chage /usr/bin/expiry \
             /usr/bin/gpasswd /usr/bin/newgrp /usr/bin/passwd /bin/su \
             /bin/mount /bin/umount /usr/bin/ssh-agent /usr/bin/crontab \
             /usr/lib/openssh/ssh-keysign /sbin/unix_chkpwd \
             /usr/lib/dbus-1.0/dbus-daemon-launch-helper; do \
      if [ -e "$f" ]; then chmod u-s,g-s "$f"; fi; \
    done; \
    if grep -rhsqvE '^[[:space:]]*(#|$|Defaults)' /etc/sudoers /etc/sudoers.d/; then \
      echo "sudoers rules present: keeping sudo setuid"; \
    else \
      chmod u-s,g-s /usr/bin/sudo; \
    fi; \
    echo "remaining setuid/setgid:"; find / -xdev -perm /6000 -type f

# Documentation (licence files are kept), man pages and non-English locales.
RUN set -eu; \
    find /usr/share/doc -type f ! -name copyright -delete; \
    find /usr/share/doc -type d -empty -delete; \
    rm -rf /usr/share/man/* /usr/share/info/* /usr/share/lintian /usr/share/linda; \
    find /usr/share/locale -mindepth 1 -maxdepth 1 -type d ! -name 'en' ! -name 'en_US' -exec rm -rf {} +; \
    rm -rf /var/cache/debconf/*-old /var/lib/dpkg/*-old

# Product metadata and the MongoDB unit alias UniFi OS expects, written at
# build time so the entrypoint does not need to modify the image at start.
ARG UOS_VERSION
RUN set -eu; \
    [ -s /usr/lib/app_model ] || echo UOSSERVER > /usr/lib/app_model; \
    if [ -n "${UOS_VERSION:-}" ]; then \
      echo "UOSSERVER.0000000.${UOS_VERSION}.0000000.000000.0000" > /usr/lib/version; \
    fi; \
    if [ -f /lib/systemd/system/mongodb.service ]; then \
      ln -sfn /lib/systemd/system/mongodb.service /etc/systemd/system/unifi-mongodb.service; \
    fi

COPY --chmod=0755 entrypoint.sh /usr/local/sbin/uos-entrypoint

# One layer, so files removed above are really gone instead of hidden under
# a whiteout. Copying the whole filesystem is the point here (DL3067).
FROM scratch
# hadolint ignore=DL3067
COPY --from=hardened / /

ARG UOS_VERSION
ENV PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    container=docker \
    UOS_VERSION=${UOS_VERSION}

# Healthy once the UniFi OS web UI answers on the local HTTPS port.
HEALTHCHECK --interval=60s --timeout=10s --start-period=10m --retries=3 \
  CMD ["curl", "-fsk", "-o", "/dev/null", "https://127.0.0.1/"]

# Runtime capabilities (README "Run"): start from --cap-drop ALL and add
# only what was shown to be needed in CI boot and lifecycle tests:
#   CHOWN, DAC_OVERRIDE, FOWNER  systemd, tmpfiles, the entrypoint and
#        Postgres/MongoDB setup create and chown state, log and runtime
#        directories owned by the service users; without them boot fails.
#   SETUID, SETGID  systemd starts every service under its own user and
#        group (User=/Group=), and sudo switches to root for the sudoers rules.
#   SETPCAP  systemd sets each unit's capability bounding set before it
#        drops privileges; without it units fail to start.
#   KILL  systemd (root) signals services owned by other users on stop and
#        restart; without it restarts fail ("Failed to kill main process")
#        and ulp-go ends up failed.
#   NET_BIND_SERVICE  nginx binds 80 and 443.
#   NET_RAW  device discovery and ping/arping style probes.
#   NET_ADMIN  UniFi OS manages routes, firewall rules and WireGuard
#        interfaces (ip, route, wg in the sudoers rules).
# AUDIT_WRITE and FSETID are not needed (sudo only logs that it cannot send
# an audit message). USER is not set: systemd must be root PID 1.
STOPSIGNAL SIGRTMIN+3
ENTRYPOINT ["/usr/local/sbin/uos-entrypoint"]
