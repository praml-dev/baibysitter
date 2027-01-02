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

cleanup() {
    sudo docker rm --force "$service" >/dev/null 2>&1 || :
    sudo "$cli" rm --name "$name" >/dev/null 2>&1 || :
}
trap cleanup EXIT

start_echo() {
    sudo docker run --detach --name "$service" --network "container:$name" "$service_image" \
        TCP-LISTEN:18080,reuseaddr,fork EXEC:/bin/cat >/dev/null
}
check_forwarding() {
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
}
relay_for_port() {
    sudo docker ps --all \
        --filter label=dev.baibysitter.forward=true \
        --filter label=dev.baibysitter.forward.protocol=tcp \
        --filter label=com.docker.compose.project \
        --filter label=com.docker.compose.service=relay \
        --filter "label=dev.baibysitter.forward.port=$port" --format '{{.ID}}'
}

sudo env B9R_GIT_SSH_DIR=none "$cli" create debian-13-minimal as "$name" >/dev/null
workspace_id=$(sudo docker inspect --format '{{.Id}}' "$name")
start_echo
sudo "$cli" forward "$port:$name:18080"
sudo env B9R_CURRENT_NAME="$name" "$cli" forward "$port:18080" | grep -q 'Already forwarding'
test "$(sudo docker inspect --format '{{.Id}}' "$name")" = "$workspace_id"
if sudo "$cli" forward "$port:$name:18081" >/dev/null 2>&1; then
    printf 'A conflicting TCP rule was accepted on port %s.\n' "$port" >&2
    exit 1
fi
check_forwarding

relay_id=$(relay_for_port)
test -n "$relay_id"
test "$(sudo docker inspect --format '{{index .Config.Labels "dev.baibysitter.forward.workspace"}}' "$relay_id")" = "$name"

# Workspace recreation leaves the Compose relay alone; the same DNS name
# resolves to the new workspace container.
sudo docker rm --force "$service" >/dev/null
printf 'y\n' | REBUILD_CLI="$cli" REBUILD_NAME="$name" script -qefc \
    'sudo env B9R_GIT_SSH_DIR=none B9R_ENGINE=docker B9R_RUNTIME=sysbox "$REBUILD_CLI" rebuild "$REBUILD_NAME"' /dev/null
new_workspace_id=$(sudo docker inspect --format '{{.Id}}' "$name")
test "$new_workspace_id" != "$workspace_id"
test "$(relay_for_port)" = "$relay_id"
test "$(sudo docker inspect --format '{{.State.Running}}' "$relay_id")" = true
start_echo
check_forwarding

sudo "$cli" unforward "$port"
test -z "$(relay_for_port)"
sudo env B9R_CURRENT_NAME="$name" "$cli" forward "$port:18080"
test -n "$(relay_for_port)"
sudo "$cli" rm --name "$name"
test -z "$(relay_for_port)"
printf 'Disposable Docker Compose TCP forwarding checks passed.\n'
