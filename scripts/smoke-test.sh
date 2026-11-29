#!/usr/bin/env bash
# Boot the built image under systemd and wait for the UniFi OS web UI.
# Usage: smoke-test.sh <image>
set -euo pipefail

image="$1"
name="uos-smoke"

docker rm -f "$name" >/dev/null 2>&1 || true
docker run -d --name "$name" \
  --cgroupns=host \
  -v /sys/fs/cgroup:/sys/fs/cgroup:rw \
  --cap-add NET_RAW --cap-add NET_ADMIN \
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
docker exec "$name" systemctl --failed --no-pager || true
docker rm -f "$name" >/dev/null
