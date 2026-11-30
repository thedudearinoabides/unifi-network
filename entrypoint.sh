#!/bin/sh
# Container entrypoint for UniFi OS Server.
# Prepares the few files the installer's systemd environment normally creates
# on a host, then hands PID 1 to systemd. It changes no network listeners,
# database authentication or firewall settings.
set -eu

log() { echo "uos-entrypoint: $*"; }

if [ -z "${UOS_SYSTEM_IP:-}" ]; then
  log "UOS_SYSTEM_IP is not set. Set it to the IP or hostname UniFi devices use to reach this server."
  exit 1
fi

# Stable controller identity, kept on the /data volume.
mkdir -p /data
if [ -n "${UOS_UUID:-}" ]; then
  echo "$UOS_UUID" > /data/uos_uuid
elif [ ! -s /data/uos_uuid ]; then
  # Random UUID with the version nibble set to 5, the form UniFi OS expects.
  sed 's/./5/15' /proc/sys/kernel/random/uuid > /data/uos_uuid
  log "generated new controller UUID"
fi

# Product metadata UniFi OS reads at startup. The image already has it (see
# the Dockerfile); it is only rewritten when it differs, so a read-only root
# filesystem is never written to here.
APP_MODEL="UOSSERVER"
[ -s /usr/lib/app_model ] || echo "$APP_MODEL" > /usr/lib/app_model
if [ -n "${UOS_VERSION:-}" ]; then
  want="${APP_MODEL}.0000000.${UOS_VERSION}.0000000.000000.0000"
  [ "$(cat /usr/lib/version 2>/dev/null || true)" = "$want" ] || echo "$want" > /usr/lib/version
fi

# Log and data directories that live on volumes or tmpfs and may start empty.
mkdir -p /var/log/nginx /var/log/mongodb /var/log/rabbitmq /var/lib/mongodb /var/lib/unifi
id nginx >/dev/null 2>&1 && chown nginx /var/log/nginx || true
if id mongodb >/dev/null 2>&1; then
  chown mongodb:mongodb /var/log/mongodb
  chown -R mongodb:mongodb /var/lib/mongodb
fi
id rabbitmq >/dev/null 2>&1 && chown rabbitmq:rabbitmq /var/log/rabbitmq || true

# The Network app expects the MongoDB unit under this alias.
if [ -f /lib/systemd/system/mongodb.service ] && [ ! -e /etc/systemd/system/unifi-mongodb.service ]; then
  ln -s /lib/systemd/system/mongodb.service /etc/systemd/system/unifi-mongodb.service
fi

# Address advertised to devices for inform/adoption.
PROPS=/var/lib/unifi/system.properties
touch "$PROPS"
if grep -q '^system_ip=' "$PROPS"; then
  sed -i "s|^system_ip=.*|system_ip=${UOS_SYSTEM_IP}|" "$PROPS"
else
  echo "system_ip=${UOS_SYSTEM_IP}" >> "$PROPS"
fi

log "starting systemd (UniFi OS Server ${UOS_VERSION:-unknown}, system_ip=${UOS_SYSTEM_IP})"
exec /sbin/init
