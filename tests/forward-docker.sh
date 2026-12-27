#!/usr/bin/env bash
set -euo pipefail

# Args: unique suffix. Creates and removes its own disposable workspace.
root=$(cd -- "$(dirname -- "$0")/.." && pwd)
name="${1:?workspace name required}-forward"
cli="$root/b9r"
port=$(shuf -i 20000-45000 -n 1)
service="${name}-forward-echo"
source "$root/lib/defaults.sh"
service_image=$B9R_DEFAULT_FORWARD_IMAGE
fixture_image="b9r-forward-update-$port"

cleanup() {
    sudo docker rm --force "$service" >/dev/null 2>&1 || :
    sudo "$cli" rm --name "$name" >/dev/null 2>&1 || :
    sudo docker image rm "$fixture_image" >/dev/null 2>&1 || :
}
trap cleanup EXIT

sudo "$cli" create debian-13 as "$name" >/dev/null
workspace_id=$(sudo docker inspect --format '{{.Id}}' "$name")
sudo docker run --detach --name "$service" --network "container:$name" "$service_image" \
    TCP-LISTEN:18080,reuseaddr,fork EXEC:/bin/cat >/dev/null

sudo "$cli" forward "$port:$name:18080"
sudo env B9R_CURRENT_NAME="$name" "$cli" forward "$port:18080" | grep -q 'Already forwarding'
test "$(sudo docker inspect --format '{{.Id}}' "$name")" = "$workspace_id"
if sudo "$cli" forward "$port:$name:18081" >/dev/null 2>&1; then
    printf 'A conflicting TCP rule was accepted on port %s.\n' "$port" >&2
    exit 1
fi

python3 - "$port" <<'PY'
import socket
import sys
import time

port = int(sys.argv[1])
for attempt in range(20):
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=2) as client:
            client.settimeout(10)
            client.sendall(b"tcp-echo\n")
            assert client.makefile("rb").readline() == b"tcp-echo\n"
        break
    except OSError:
        if attempt == 19:
            raise
        time.sleep(0.5)
PY

# An old relay image is replaced using its recorded forwarding rule.
printf 'FROM %s\nLABEL dev.baibysitter.ci=old\n' "$service_image" | sudo docker build -q -t "$fixture_image" - >/dev/null
relay="b9r-forward-tcp-$port"
network=$(sudo docker network inspect --format '{{.Id}}' b9r-workspaces)
sudo docker rm -f "$relay" >/dev/null
sudo docker run --detach --name "$relay" --restart unless-stopped --network "$network" \
    --label dev.baibysitter.forward=true --label dev.baibysitter.forward.protocol=tcp \
    --label "dev.baibysitter.forward.port=$port" --label "dev.baibysitter.forward.workspace=$name" \
    --label "dev.baibysitter.forward.target=$workspace_id" --label dev.baibysitter.forward.target-port=18080 \
    --publish "0.0.0.0:$port:$port/tcp" "$fixture_image" \
    "TCP-LISTEN:$port,reuseaddr,fork" "TCP:$name:18080" >/dev/null
old_relay=$(sudo docker inspect --format '{{.Id}}' "$relay")
sudo env B9R_ENGINE=docker B9R_RUNTIME=sysbox "$root/hooks/update/30-forwarding"
test "$(sudo docker inspect --format '{{.Id}}' "$relay")" != "$old_relay"
test "$(sudo docker inspect --format '{{.Image}}' "$relay")" = "$(sudo docker image inspect --format '{{.Id}}' "$service_image")"
test "$(sudo docker inspect --format '{{index .Config.Labels "dev.baibysitter.forward.target"}}' "$relay")" = "$workspace_id"

# Recreating the workspace keeps the rule but retargets the new container ID.
sudo docker rm -f "$service" >/dev/null
rebuild_started=$SECONDS
printf 'y\n' | REBUILD_CLI="$cli" REBUILD_NAME="$name" script -qefc \
    'sudo env B9R_ENGINE=docker B9R_RUNTIME=sysbox "$REBUILD_CLI" rebuild "$REBUILD_NAME"' /dev/null
if [[ -n ${GITHUB_STEP_SUMMARY-} ]]; then
    printf '| Forced rebuild (within forwarding tests) | %ss |\n' "$((SECONDS - rebuild_started))" >>"$GITHUB_STEP_SUMMARY"
fi
new_workspace_id=$(sudo docker inspect --format '{{.Id}}' "$name")
test "$new_workspace_id" != "$workspace_id"
test "$(sudo docker inspect --format '{{index .Config.Labels "dev.baibysitter.forward.target"}}' "$relay")" = "$new_workspace_id"
test "$(sudo docker inspect --format '{{.State.Running}}' "$relay")" = true

sudo "$cli" unforward "$port"
forwarders() {
    sudo docker ps --all --filter label=dev.baibysitter.forward=true \
        --format '{{.Label "dev.baibysitter.forward.workspace"}}'
}
if forwarders | grep -Fxq "$name"; then
    printf 'b9r unforward left a relay for %s.\n' "$name" >&2
    exit 1
fi
sudo env B9R_CURRENT_NAME="$name" "$cli" forward "$port:18080"
forwarders | grep -Fxq "$name"
sudo "$cli" rm --name "$name"
if forwarders | grep -Fxq "$name"; then
    printf 'b9r rm left forwarding relays for %s.\n' "$name" >&2
    exit 1
fi
printf 'Disposable Docker TCP forwarding checks passed.\n'
