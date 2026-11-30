#!/usr/bin/env bash
# Boot the built image the way it is meant to be run (hardened runtime
# options from the README) and wait for the UniFi OS web UI. Then print a
# runtime report: what runs, what listens, what has elevated rights.
# Usage: smoke-test.sh <image>
set -euo pipefail

image="$1"
name="uos-smoke"
report="runtime-report.md"

# Hardened runtime, the same options the README documents: every capability
# dropped except the ones systemd and UniFi OS use (reasons in the
# Dockerfile), and a process limit. no-new-privileges is not used: UniFi's
# services run sudo for rules in /etc/sudoers.d, which it would break.
caps=(CHOWN DAC_OVERRIDE FOWNER KILL SETGID SETUID SETPCAP
      NET_BIND_SERVICE NET_RAW NET_ADMIN)
cap_args=(--cap-drop ALL)
for c in "${caps[@]}"; do cap_args+=(--cap-add "$c"); done

docker rm -f "$name" >/dev/null 2>&1 || true
docker run -d --name "$name" \
  "${cap_args[@]}" \
  --pids-limit 4096 \
  --cgroupns=host \
  -v /sys/fs/cgroup:/sys/fs/cgroup:rw \
  --tmpfs /run:exec --tmpfs /run/lock --tmpfs /tmp:exec \
  --tmpfs /var/lib/journal --tmpfs /var/opt/unifi/tmp:size=64m \
  -e UOS_SYSTEM_IP=127.0.0.1 \
  -p 127.0.0.1:11443:443 \
  "$image" >/dev/null

deadline=$((SECONDS + 600))
until code="$(curl -sk -o /dev/null -w '%{http_code}' https://127.0.0.1:11443/)" && [[ "$code" =~ ^(200|301|302)$ ]]; do
  if ! docker inspect -f '{{.State.Running}}' "$name" | grep -q true; then
    echo "container exited" >&2; docker logs --tail 200 "$name" >&2; exit 1
  fi
  if [ "$SECONDS" -ge "$deadline" ]; then
    echo "web UI did not come up within 10 minutes (last HTTP code: ${code:-none})" >&2
    docker exec "$name" systemctl --failed --no-pager >&2 || true
    docker logs --tail 200 "$name" >&2
    exit 1
  fi
  sleep 10
done
echo "web UI answered HTTP $code after ${SECONDS}s"

# The UniFi Network application (device inform port 8080) must come up too.
until docker exec "$name" curl -fs http://127.0.0.1:8080/status 2>/dev/null | grep -q '"rc":"ok"'; do
  if [ "$SECONDS" -ge "$deadline" ]; then
    echo "UniFi Network application did not report ready on :8080/status" >&2
    docker exec "$name" systemctl status unifi.service --no-pager >&2 || true
    exit 1
  fi
  sleep 10
done
network_at=$SECONDS
echo "UniFi Network application ready after ${network_at}s"

# Give the remaining services a moment, then require a clean systemd state.
sleep 30
state="$(docker exec "$name" systemctl is-system-running 2>/dev/null || true)"
failed="$(docker exec "$name" systemctl --failed --no-legend --plain 2>/dev/null || true)"

# UniFi's services use sudo for the commands allowed in /etc/sudoers.d
# (the Network app runs "sudo test" as the unifi user, for example).
if docker exec -u unifi "$name" sudo -n /usr/bin/test -e / 2>/dev/null; then
  sudo_ok=yes
else
  sudo_ok="no: $(docker exec -u unifi "$name" sudo -n /usr/bin/test -e / 2>&1 || true)"
fi

x() { docker exec "$name" sh -c "$1" 2>/dev/null || true; }
{
  echo "### Runtime report ($(docker exec "$name" uname -m))"
  echo
  echo "- systemd state: \`${state}\`"
  echo "- web UI: HTTP ${code}; UniFi Network ready after ${network_at}s"
  echo "- runtime: \`--cap-drop ALL --cap-add ${caps[*]}\`, \`--pids-limit 4096\`"
  echo "- sudo for UniFi's service accounts works: ${sudo_ok}"
  echo
  echo "<details><summary>Failed units</summary>"; echo; echo '```'; echo "${failed:-none}"; echo '```'; echo "</details>"
  echo "<details><summary>Running services</summary>"; echo; echo '```'
  x "systemctl list-units --type=service --state=running --no-legend --plain | awk '{print \$1}'"
  echo '```'; echo "</details>"
  echo "<details><summary>Enabled services and timers</summary>"; echo; echo '```'
  x "systemctl list-unit-files --type=service,timer --state=enabled --no-legend --plain | awk '{print \$1}'"
  echo '```'; echo "</details>"
  echo "<details><summary>Listening sockets</summary>"; echo; echo '```'
  x "ss -Hlntup | awk '{print \$1, \$5, \$7}' | sort -u"
  echo '```'; echo "</details>"
  echo "<details><summary>setuid / setgid files</summary>"; echo; echo '```'
  x "find / -xdev -perm /6000 -type f 2>/dev/null"
  echo '```'; echo "</details>"
  echo "<details><summary>Accounts with a login shell</summary>"; echo; echo '```'
  x "awk -F: '\$7 !~ /(nologin|false)\$/ {print \$1\":\"\$7}' /etc/passwd"
  echo '```'; echo "</details>"
  echo "<details><summary>Processes by user</summary>"; echo; echo '```'
  x "ps -eo user=,comm= | sort | uniq -c | sort -rn"
  echo '```'; echo "</details>"
  echo "<details><summary>Capabilities of PID 1</summary>"; echo; echo '```'
  x "grep -E 'Cap(Eff|Bnd)' /proc/1/status"
  echo '```'; echo "</details>"
  echo "<details><summary>Largest packages (KiB)</summary>"; echo; echo '```'
  x "dpkg-query -W -f='\${Installed-Size} \${Package}\n' | sort -rn | head -40"
  echo '```'; echo "</details>"
  echo "<details><summary>Disk use</summary>"; echo; echo '```'
  x "du -sh /usr /usr/share/doc /usr/share/man /usr/share/locale /usr/lib/unifi /usr/share/unifi-core /var/lib/apt/lists 2>/dev/null"
  echo '```'; echo "</details>"
} > "$report"
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then cat "$report" >> "$GITHUB_STEP_SUMMARY"; fi

docker rm -f "$name" >/dev/null

if [ "$sudo_ok" != yes ]; then
  echo "sudo as the unifi user failed (${sudo_ok})" >&2
  exit 1
fi
if [ "$state" != running ]; then
  echo "systemd is '${state}', not 'running'; failed units:" >&2
  echo "$failed" >&2
  exit 1
fi
