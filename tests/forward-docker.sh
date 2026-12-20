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

sudo "$cli" create debian-13 as "$name" >/dev/null
workspace_id=$(sudo docker inspect --format '{{.Id}}' "$name")
sudo docker run --detach --name "$service" --network "container:$name" "$service_image" \
    TCP-LISTEN:18080,reuseaddr,fork EXEC:/bin/cat >/dev/null
sudo docker run --detach --name "${service}-udp" --network "container:$name" "$service_image" \
    UDP-RECVFROM:18053,reuseaddr,fork SYSTEM:cat >/dev/null

sudo "$cli" forward "$port:$name:18080"
sudo "$cli" forward "$port:$name:18080/tcp" | grep -q 'Already forwarding'
sudo "$cli" forward "$port:$name:18053/udp"
test "$(sudo docker inspect --format '{{.Id}}' "$name")" = "$workspace_id"
if sudo "$cli" forward "$port:$name:18081/tcp" >/dev/null 2>&1; then
    printf 'A conflicting TCP rule was accepted on port %s.\n' "$port" >&2
    exit 1
fi

# Verify byte-for-byte TCP echo, concurrent UDP request/reply, and that removing
# the TCP rule leaves UDP on the same host port available.
python3 - "$port" <<'PY'
import concurrent.futures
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

def udp_echo(index):
    message = f"udp-{index}".encode()
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as client:
        client.settimeout(10)
        client.sendto(message, ("127.0.0.1", port))
        reply, _ = client.recvfrom(128)
        assert reply == message, (message, reply)

with concurrent.futures.ThreadPoolExecutor(max_workers=8) as clients:
    list(clients.map(udp_echo, range(16)))
PY

sudo "$cli" unforward "$port/tcp"
python3 - "$port" <<'PY'
import socket
import sys
port = int(sys.argv[1])
with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as client:
    client.settimeout(10)
    client.sendto(b"udp-after-tcp-remove", ("127.0.0.1", port))
    assert client.recvfrom(128)[0] == b"udp-after-tcp-remove"
PY

# b9r rm removes remaining relays before deleting the workspace.
sudo "$cli" rm --name "$name"
trap - EXIT
sudo docker rm --force "$service" "${service}-udp" >/dev/null 2>&1 || :
if sudo docker ps --all --filter label=dev.baibysitter.forward=true \
    --format '{{.Label "dev.baibysitter.forward.workspace"}}' | grep -Fxq "$name"; then
    printf 'b9r rm left forwarding relays for %s.\n' "$name" >&2
    exit 1
fi
printf 'Disposable Docker TCP/UDP forwarding checks passed.\n'
