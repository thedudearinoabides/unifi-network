#!/bin/sh
# Entrypoint for the UniFi Network application.
#
# Compatible with linuxserver/unifi-network-application: same /config
# layout (data in /config/data, logs in /config/logs), same MONGO_* and
# MEM_* variables, same first-start behaviour:
#   - /config/data/system.properties is only written when it has no
#     db.mongo.uri yet. An existing file is never replaced; when it exists
#     without database settings, they are appended to it.
#   - a self-signed keystore is created when there is none.
# Then Java runs under tini as PID 1. Nothing here needs root.
#
#   unifi-network              start the application
#   unifi-network healthcheck  exit 0 when the inform port /status says "rc":"ok"
set -eu

DATA=/config/data
LOGS=/config/logs
RUN=/tmp/unifi
PROPS="$DATA/system.properties"
NATIVE=/usr/lib/unifi/lib/native/jar

log() { echo "unifi-network: $*" >&2; }

prop() { sed -n "s/^$1=//p" "$PROPS" 2>/dev/null | tail -n 1; }

number() {
  case "$1" in
    ''|*[!0-9]*) return 1 ;;
    *) [ "$1" -gt 0 ] ;;
  esac
}

if [ "${1:-}" = healthcheck ]; then
  port="$(prop unifi.http.port)"
  number "$port" || port=8080
  status="$(printf 'GET /status HTTP/1.0\r\nHost: 127.0.0.1\r\n\r\n' |
    nc -N -w 5 127.0.0.1 "$port" 2>/dev/null)" || exit 1
  case "$status" in *'"rc":"ok"'*) exit 0 ;; esac
  exit 1
fi

if ! mkdir -p "$DATA" "$LOGS" 2>/dev/null || [ ! -w "$DATA" ] || [ ! -w "$LOGS" ]; then
  log "/config must be writable by uid $(id -u) gid $(id -g); for example: chown -R $(id -u):$(id -g) /path/to/config"
  exit 1
fi
if ! mkdir -p "$RUN/work/ROOT" 2>/dev/null; then
  log "/tmp must be writable; with --read-only add --tmpfs /tmp"
  exit 1
fi

# Database settings, the way linuxserver's image writes them.
if ! grep -q '^db\.mongo\.uri=' "$PROPS" 2>/dev/null; then
  if [ -z "${MONGO_HOST:-}" ]; then
    log "no db.mongo.uri in $PROPS and MONGO_HOST is not set; set MONGO_HOST, MONGO_PORT, MONGO_USER, MONGO_PASS and MONGO_DBNAME"
    exit 1
  fi
  mongo_port="${MONGO_PORT:-27017}"
  mongo_db="${MONGO_DBNAME:-unifi}"
  number "$mongo_port" || { log "MONGO_PORT must be a port number"; exit 1; }
  case "$mongo_db" in
    ''|*[!A-Za-z0-9_-]*) log "MONGO_DBNAME may only contain letters, digits, _ and -"; exit 1 ;;
  esac
  case "$MONGO_HOST" in
    *[!][A-Za-z0-9.:_-]*) log "MONGO_HOST must be a host name or IP address"; exit 1 ;;
  esac
  tls=false
  case "${MONGO_TLS:-}" in [Tt][Rr][Uu][Ee]) tls=true ;; esac
  auth=""
  [ -z "${MONGO_AUTHSOURCE:-}" ] || auth="&authSource=${MONGO_AUTHSOURCE}"
  creds=""
  [ -z "${MONGO_USER:-}" ] || creds="${MONGO_USER}:${MONGO_PASS:-}@"

  if command -v nc >/dev/null 2>&1; then
    log "waiting for MongoDB at ${MONGO_HOST}:${mongo_port}"
    tries=0
    until nc -z -w 2 "$MONGO_HOST" "$mongo_port" >/dev/null 2>&1; do
      tries=$((tries + 1))
      [ "$tries" -lt 30 ] || { log "MongoDB at ${MONGO_HOST}:${mongo_port} is not reachable"; exit 1; }
      sleep 2
    done
  fi

  if [ -e "$PROPS" ]; then
    log "adding MongoDB settings to the existing $PROPS"
    # keep the last line intact if it has no newline
    [ -z "$(tail -c 1 "$PROPS")" ] || echo >> "$PROPS"
  else
    log "first start: writing $PROPS"
  fi
  # The file holds the database password.
  ( umask 077
    {
      echo "## written by the container on first start from MONGO_* variables"
      echo "db.mongo.local=false"
      echo "db.mongo.uri=mongodb://${creds}${MONGO_HOST}:${mongo_port}/${mongo_db}?tls=${tls}${auth}"
      echo "statdb.mongo.uri=mongodb://${creds}${MONGO_HOST}:${mongo_port}/${mongo_db}_stat?tls=${tls}${auth}"
      echo "unifi.db.name=${mongo_db}"
    } >> "$PROPS" )
fi

if [ ! -e "$DATA/keystore" ]; then
  log "creating a self-signed certificate in $DATA/keystore"
  "$JAVA_HOME/bin/keytool" -genkey -keyalg RSA -alias unifi -keystore "$DATA/keystore" \
    -storepass aircontrolenterprise -keypass aircontrolenterprise -validity 3650 \
    -keysize 4096 -dname "cn=unifi" -ext san=dns:unifi
fi

mem_limit="${MEM_LIMIT:-1024}"
mem_startup="${MEM_STARTUP:-1024}"
[ "$mem_limit" != default ] || mem_limit=1024
[ "$mem_startup" != default ] || mem_startup=1024
number "$mem_limit" || { log "MEM_LIMIT must be a number of MiB"; exit 1; }
number "$mem_startup" || { log "MEM_STARTUP must be a number of MiB"; exit 1; }
[ "$mem_startup" -le "$mem_limit" ] || mem_startup="$mem_limit"

log "starting UniFi Network ${UNIFI_VERSION_FULL:-} as uid $(id -u) gid $(id -g), heap ${mem_startup}M to ${mem_limit}M"
cd /config
exec tini -g -- "$JAVA_HOME/bin/java" \
  "-Xms${mem_startup}M" \
  "-Xmx${mem_limit}M" \
  -Dlog4j2.formatMsgNoLookups=true \
  -Dfile.encoding=UTF-8 \
  -Djava.awt.headless=true \
  -Dapple.awt.UIElement=true \
  -Dunifi.core.enabled=false \
  -Dunifi.mongodb.service.enabled=false \
  -Duser.home=/config \
  "-Djna.boot.library.path=${NATIVE}" \
  -Djna.nounpack=true \
  "-Dorg.sqlite.lib.path=${NATIVE}" \
  -Dorg.sqlite.lib.name=libsqlitejdbc.so \
  "-Dorg.xerial.snappy.lib.path=${NATIVE}" \
  -Dorg.xerial.snappy.lib.name=libsnappyjava.so \
  -XX:+UseParallelGC \
  -XX:+ExitOnOutOfMemoryError \
  -XX:+CrashOnOutOfMemoryError \
  "-XX:ErrorFile=${LOGS}/hs_err_pid%p.log" \
  --add-opens java.base/java.lang=ALL-UNNAMED \
  --add-opens java.base/java.time=ALL-UNNAMED \
  --add-opens java.base/sun.security.util=ALL-UNNAMED \
  --add-opens java.base/java.io=ALL-UNNAMED \
  --add-opens java.rmi/sun.rmi.transport=ALL-UNNAMED \
  -jar /usr/lib/unifi/lib/ace.jar start
