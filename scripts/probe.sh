#!/usr/bin/env bash
# TEMPORARY: boot the image under one runtime variant and report whether
# UniFi OS still comes up cleanly. Usage: probe.sh <image> <variant>
#   base         the validated capability set
#   -CAP         the validated set minus CAP
#   ro           --read-only root with tmpfs and volumes for writable paths
set -euo pipefail

image="$1"
variant="$2"
name="uos-probe"

caps=(CHOWN DAC_OVERRIDE FOWNER FSETID KILL SETGID SETUID SETPCAP
      NET_BIND_SERVICE NET_RAW NET_ADMIN AUDIT_WRITE)
extra=()
case "$variant" in
  base) ;;
  -*)
    drop="${variant#-}"
    keep=()
    for c in "${caps[@]}"; do [ "$c" = "$drop" ] || keep+=("$c"); done
    caps=("${keep[@]}")
    ;;
  ro)
    extra=(--read-only)
    for v in /persistent /var/log /data /srv /var/lib/unifi /var/lib/mongodb /etc/rabbitmq/ssl; do
      extra+=(-v "$v")
    done
    ;;
  *) echo "unknown variant $variant" >&2; exit 2 ;;
esac
cap_args=(--cap-drop ALL)
for c in "${caps[@]}"; do cap_args+=(--cap-add "$c"); done

docker run -d --name "$name" \
  "${cap_args[@]}" "${extra[@]}" \
  --security-opt no-new-privileges \
  --pids-limit 4096 \
  --cgroupns=host \
  -v /sys/fs/cgroup:/sys/fs/cgroup:rw \
  --tmpfs /run:exec --tmpfs /run/lock --tmpfs /tmp:exec \
  --tmpfs /var/lib/journal --tmpfs /var/opt/unifi/tmp:size=64m \
  -e UOS_SYSTEM_IP=127.0.0.1 \
  -p 127.0.0.1:11443:443 \
  "$image" >/dev/null

result=pass
why=""
deadline=$((SECONDS + 420))
until code="$(curl -sk -o /dev/null -w '%{http_code}' https://127.0.0.1:11443/)" && [[ "$code" =~ ^(200|301|302)$ ]]; do
  if ! docker inspect -f '{{.State.Running}}' "$name" | grep -q true; then result=fail; why="container exited"; break; fi
  if [ "$SECONDS" -ge "$deadline" ]; then result=fail; why="web UI not up (last ${code:-none})"; break; fi
  sleep 10
done
if [ "$result" = pass ]; then
  until docker exec "$name" curl -fs http://127.0.0.1:8080/status 2>/dev/null | grep -q '"rc":"ok"'; do
    if [ "$SECONDS" -ge "$deadline" ]; then result=fail; why="Network app not ready"; break; fi
    sleep 10
  done
fi
sleep 30
state="$(docker exec "$name" systemctl is-system-running 2>/dev/null || true)"
failed="$(docker exec "$name" systemctl --failed --no-legend --plain 2>/dev/null || true)"
if [ "$result" = pass ] && { [ "$state" != running ] || [ -n "$failed" ]; }; then
  result=fail; why="systemd $state"
fi

{
  echo "### probe ${variant}: **${result}** ${why} (${SECONDS}s)"
  echo '```'
  echo "caps: ${caps[*]} extra: ${extra[*]:-}"
  echo "state: $state"
  echo "failed: ${failed:-none}"
  echo '```'
  if [ "$result" = fail ]; then
    echo '<details><summary>diagnostics</summary>'; echo; echo '```'
    docker logs --tail 60 "$name" 2>&1 || true
    for u in $(echo "$failed" | awk '{print $1}'); do
      docker exec "$name" systemctl status "$u" --no-pager -l 2>&1 | tail -25 || true
    done
    docker exec "$name" sh -c "journalctl -b --no-pager -p warning | tail -120" 2>&1 || true
    docker exec "$name" sh -c "journalctl -b --no-pager | grep -iE 'read-only|EROFS|operation not permitted|EPERM|permission denied' | sort | uniq -c | sort -rn | head -60" 2>&1 || true
    echo '```'; echo '</details>'
  fi
  if [ "$variant" = base ]; then
    echo '<details><summary>sudo / setuid users</summary>'; echo; echo '```'
    docker exec "$name" sh -c "grep -rhvE '^[[:space:]]*(#|\$)' /etc/sudoers /etc/sudoers.d/ 2>/dev/null" || true
    echo '--- references to sudo in UniFi files'
    docker exec "$name" sh -c "grep -rlsI --exclude-dir=node_modules -E '(^|[^a-z])sudo ' /usr/lib/unifi/bin /usr/share/unifi-core /usr/sbin /usr/bin /usr/lib/systemd/system /etc/systemd /usr/local 2>/dev/null | head -40" || true
    echo '--- dbus activation units'
    docker exec "$name" sh -c "ls /usr/share/dbus-1/system-services/ 2>/dev/null; grep -l SystemdService /usr/share/dbus-1/system-services/* 2>/dev/null" || true
    echo '```'; echo '</details>'
  fi
} > "probe-${variant}.md"
if [ "$variant" = base ] || [ "$variant" = ro ]; then
  docker diff "$name" 2>/dev/null | grep -vE '^. /(run|tmp|proc|sys|dev)(/|$)' | head -300 > "diff-${variant}.txt" || true
fi
cat "probe-${variant}.md"
[ -n "${GITHUB_STEP_SUMMARY:-}" ] && cat "probe-${variant}.md" >> "$GITHUB_STEP_SUMMARY"
docker rm -f "$name" >/dev/null
[ "$result" = pass ]
