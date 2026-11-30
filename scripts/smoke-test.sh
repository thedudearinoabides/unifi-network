#!/usr/bin/env bash
# Run the built image the way the README documents (read-only root, no
# capabilities, no-new-privileges, arbitrary non-root UID, empty /config)
# against a real MongoDB 7.0 set up like linuxserver's init-mongo.sh, and
# wait until the application reports itself up. Then restart it and check
# that it reuses the system.properties it wrote (no MONGO_* needed any more),
# and write a runtime report: what runs and as whom, what listens, what has
# elevated rights, image size.
# Usage: smoke-test.sh <image>
set -euo pipefail

image="$1"
mongo_image="mongo:7.0@sha256:41e8195b2791692695e1dc9bd21cd51d0a3af05fff8ace9304a5c1acf94f1ae1"
net="unifi-smoke"
db="unifi-smoke-db"
name="unifi-smoke"
report="runtime-report.md"
uid=1000
gid=1000
root_pass="$(openssl rand -hex 16)"
unifi_pass="$(openssl rand -hex 16)"

config="$(mktemp -d)"
initdir="$(mktemp -d)"
sudo chown "${uid}:${gid}" "$config"
sudo chmod 0750 "$config"

cleanup() {
  docker rm -f "$name" "$db" >/dev/null 2>&1 || true
  docker network rm "$net" >/dev/null 2>&1 || true
  sudo rm -rf "$config" "$initdir"
}
trap cleanup EXIT

fail() {
  echo "$*" >&2
  docker logs --tail 200 "$name" >&2 2>&1 || true
  sudo grep -E '^\[' "$config/logs/server.log" 2>/dev/null | grep -v 'ULP manifest' | tail -n 80 >&2 || true
  exit 1
}

# linuxserver's init-mongo.sh (README of linuxserver/unifi-network-application)
cat > "$initdir/init-mongo.sh" <<'EOF'
#!/bin/bash
mongosh <<EOJS
use ${MONGO_AUTHSOURCE}
db.auth("${MONGO_INITDB_ROOT_USERNAME}", "${MONGO_INITDB_ROOT_PASSWORD}")
db.createUser({
  user: "${MONGO_USER}",
  pwd: "${MONGO_PASS}",
  roles: [
    "clusterMonitor",
    { db: "${MONGO_DBNAME}", role: "dbOwner" },
    { db: "${MONGO_DBNAME}_stat", role: "dbOwner" },
    { db: "${MONGO_DBNAME}_audit", role: "dbOwner" },
    { db: "${MONGO_DBNAME}_restore", role: "dbOwner" }
  ]
})
EOJS
EOF
# mongod runs the init scripts as its own user (uid 999)
chmod 0755 "$initdir" "$initdir/init-mongo.sh"

docker rm -f "$name" "$db" >/dev/null 2>&1 || true
docker network rm "$net" >/dev/null 2>&1 || true
docker network create "$net" >/dev/null

docker run -d --name "$db" --network "$net" \
  -e MONGO_INITDB_ROOT_USERNAME=root \
  -e MONGO_INITDB_ROOT_PASSWORD="$root_pass" \
  -e MONGO_USER=unifi \
  -e MONGO_PASS="$unifi_pass" \
  -e MONGO_DBNAME=unifi \
  -e MONGO_AUTHSOURCE=admin \
  -v "$initdir:/docker-entrypoint-initdb.d:ro" \
  "$mongo_image" >/dev/null

# Ready when the unifi user can log in over the network (the init script
# runs against a temporary local-only mongod first).
deadline=$((SECONDS + 180))
until docker exec "$db" mongosh --quiet --host "$db" -u unifi -p "$unifi_pass" \
        --authenticationDatabase admin --eval 'db.runCommand({ping: 1}).ok' 2>/dev/null | grep -qx 1; do
  [ "$SECONDS" -lt "$deadline" ] || { docker logs --tail 100 "$db" >&2; echo "MongoDB did not come up" >&2; exit 1; }
  sleep 3
done
echo "MongoDB ready after ${SECONDS}s"

hardened=(--read-only --cap-drop ALL --security-opt no-new-privileges
          --user "${uid}:${gid}" --tmpfs /tmp)

start() {
  docker run -d --name "$name" --network "$net" \
    "${hardened[@]}" \
    -v "${config}:/config" \
    -p 127.0.0.1:18080:8080 \
    -p 127.0.0.1:18443:8443 \
    "$@" \
    "$image" >/dev/null
}

wait_up() {
  # Ready: the inform port answers "rc":"ok" and the HTTPS API reports the
  # server up (the same check linuxserver uses: .meta.up on 8443/status).
  local deadline=$((SECONDS + 600)) begin=$SECONDS status="" ui=""
  until status="$(curl -fsS --max-time 5 http://127.0.0.1:18080/status 2>/dev/null)" &&
        grep -q '"rc":"ok"' <<<"$status" &&
        ui="$(curl -fsSk --max-time 5 https://127.0.0.1:18443/status 2>/dev/null)" &&
        grep -q '"up":true' <<<"$ui"; do
    docker inspect -f '{{.State.Running}}' "$name" | grep -q true || fail "container exited"
    [ "$SECONDS" -lt "$deadline" ] || fail "not up within 10 minutes (8080: ${status:-none}; 8443: ${ui:-none})"
    sleep 5
  done
  echo "$status" > status.json
  echo "$ui" > status-ui.json
  echo $((SECONDS - begin))
}

# First start: empty /config, database settings from MONGO_*.
start -e MONGO_HOST="$db" -e MONGO_PORT=27017 -e MONGO_USER=unifi -e MONGO_PASS="$unifi_pass" \
      -e MONGO_DBNAME=unifi -e MONGO_AUTHSOURCE=admin -e MEM_LIMIT=1024 -e MEM_STARTUP=512
first="$(wait_up)"
echo "first start: up after ${first}s: $(cat status.json)"

props="$config/data/system.properties"
sudo test -f "$props" || fail "system.properties was not written"
# The application rewrites the file in Java properties format (":" and "="
# escaped with a backslash), so compare the parsed values.
propval() { sudo sed -n "s/^$1=//p" "$props" | sed 's/\\\(.\)/\1/g' | tail -n 1; }
mongo_settings() { for k in db.mongo.uri statdb.mongo.uri unifi.db.name; do echo "$k=$(propval "$k")"; done; }
[ "$(propval db.mongo.uri)" = "mongodb://unifi:${unifi_pass}@${db}:27017/unifi?tls=false&authSource=admin" ] ||
  fail "system.properties has unexpected database settings: $(propval db.mongo.uri | sed 's/:[^:@]*@/:***@/')"
sudo test -s "$config/data/keystore" || fail "no keystore was created"
props_settings="$(mongo_settings)"
props_keys="$(sudo grep -cE '^[a-z]' "$props" || true)"
props_mode="$(sudo stat -c '%a %u:%g' "$props")"

# HTTPS UI answers too.
https_code="$(curl -sk -o /dev/null -w '%{http_code}' --max-time 10 https://127.0.0.1:18443/status || true)"

# The image's own healthcheck command.
health=""
docker exec "$name" /usr/local/bin/unifi-network healthcheck && health=ok

# What is in the database (written by the application, read as root).
mongo_dbs="$(docker exec "$db" mongosh --quiet -u root -p "$root_pass" --authenticationDatabase admin \
  --eval 'db.adminCommand({listDatabases: 1}).databases.map(d => d.name).join(" ")' 2>/dev/null || true)"
grep -qw unifi <<<"$mongo_dbs" || fail "no unifi database in MongoDB (found: $mongo_dbs)"

x() { docker exec "$name" sh -c "$1" 2>/dev/null || true; }
size_bytes="$(docker image inspect --format '{{.Size}}' "$image")"
setuid="$(x "find / -xdev -perm /6000 -type f 2>/dev/null")"
setuid_count="$(printf '%s' "$setuid" | grep -c . || true)"
procs="$(x "ps -o user,pid,args")"
ids="$(x 'id')"
sockets="$(x "netstat -lntu 2>/dev/null || (cat /proc/net/tcp /proc/net/tcp6 /proc/net/udp /proc/net/udp6)")"
caps="$(x "grep -E 'Cap(Inh|Prm|Eff|Bnd|Amb)|NoNewPrivs' /proc/1/status")"
# shellcheck disable=SC2016
java_version="$(x '"$JAVA_HOME/bin/java" -version 2>&1')"
# shellcheck disable=SC2016
writable="$(x 'for p in / /usr/lib/unifi /usr/lib/unifi/lib /etc /config /tmp; do if touch "$p/.probe" 2>/dev/null; then rm -f "$p/.probe"; echo "$p writable"; else echo "$p read-only"; fi; done')"
config_tree="$(sudo find "$config" -maxdepth 2 | sed "s#^$config#/config#" | sort)"
errors="$(sudo grep -hE '^\[.*(ERROR|WARN)|UnsatisfiedLinkError|failed to load' "$config/logs/server.log" 2>/dev/null | grep -v 'ULP manifest' | sort -u | head -60 || true)"
container_log="$(docker logs "$name" 2>&1 | tail -40)"

# Restart: stop gracefully, start again without any MONGO_* variable. The
# application must come up from the system.properties it wrote.
stop_begin=$SECONDS
docker stop -t 120 "$name" >/dev/null
stop_secs=$((SECONDS - stop_begin))
exit_code="$(docker inspect -f '{{.State.ExitCode}}' "$name")"
docker rm "$name" >/dev/null
start
second="$(wait_up)"
echo "restart: up after ${second}s without MONGO_* variables"
[ "$(mongo_settings)" = "$props_settings" ] || fail "database settings in system.properties changed on restart"
restart_log="$(docker logs "$name" 2>&1 | grep -E '^unifi-network:' || true)"
grep -q 'first start' <<<"$restart_log" && fail "restart wrote system.properties again"

{
  echo "### Runtime report ($(docker exec "$name" uname -m))"
  echo
  echo "- run as: \`--user ${uid}:${gid} --read-only --cap-drop ALL --security-opt no-new-privileges --tmpfs /tmp\`, MongoDB \`${mongo_image%@*}\` on a private network"
  echo "- first start (empty \`/config\`): \`/status\` up after ${first}s; HTTPS UI \`/status\`: HTTP ${https_code}; healthcheck: ${health:-FAILED}"
  echo "- \`system.properties\` written from \`MONGO_*\` (mode ${props_mode}, ${props_keys} settings after the application rewrote it), keystore created; databases: \`${mongo_dbs}\`"
  echo "- stop: ${stop_secs}s, exit code ${exit_code}; restart without \`MONGO_*\`: up after ${second}s, database settings reused unchanged"
  echo "- process identity: \`${ids}\`"
  echo "- setuid / setgid files: ${setuid_count}"
  echo "- image size (uncompressed): $((size_bytes / 1024 / 1024)) MiB"
  echo
  echo "<details><summary>/status (8080 and 8443)</summary>"; echo; echo '```'; cat status.json; echo; cat status-ui.json; echo; echo '```'; echo "</details>"
  echo "<details><summary>Running processes</summary>"; echo; echo '```'; echo "$procs"; echo '```'; echo "</details>"
  echo "<details><summary>Listening sockets</summary>"; echo; echo '```'; echo "$sockets"; echo '```'; echo "</details>"
  echo "<details><summary>setuid / setgid files</summary>"; echo; echo '```'; echo "${setuid:-none}"; echo '```'; echo "</details>"
  echo "<details><summary>Capabilities of PID 1</summary>"; echo; echo '```'; echo "$caps"; echo '```'; echo "</details>"
  echo "<details><summary>Write test (only /config and /tmp may be writable)</summary>"; echo; echo '```'; echo "${writable:-none}"; echo '```'; echo "</details>"
  echo "<details><summary>/config after first start</summary>"; echo; echo '```'; echo "$config_tree"; echo '```'; echo "</details>"
  echo "<details><summary>Java</summary>"; echo; echo '```'; echo "$java_version"; echo '```'; echo "</details>"
  echo "<details><summary>Installed packages</summary>"; echo; echo '```'
  x "apk info -v 2>/dev/null | sort"
  echo '```'; echo "</details>"
  echo "<details><summary>Disk use</summary>"; echo; echo '```'
  x "du -sh /usr/lib/unifi /usr/lib/unifi/lib /usr/lib/unifi/webapps /usr/lib/jvm /usr /lib /etc 2>/dev/null"
  echo '```'; echo "</details>"
  echo "<details><summary>Container log (first start)</summary>"; echo; echo '```'; echo "$container_log"; echo '```'; echo "</details>"
  echo "<details><summary>Errors and warnings in server.log (ULP manifest retries omitted)</summary>"; echo; echo '```'; echo "${errors:-none}"; echo '```'; echo "</details>"
} > "$report"
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then cat "$report" >> "$GITHUB_STEP_SUMMARY"; fi
cat "$report"

[ "$health" = ok ] || { echo "in-container healthcheck failed" >&2; exit 1; }
[ "$setuid_count" -eq 0 ] || { echo "setuid/setgid files present" >&2; exit 1; }
if grep -qE 'UnsatisfiedLinkError|failed to load' <<<"$errors"; then
  echo "a native library failed to load" >&2
  exit 1
fi
