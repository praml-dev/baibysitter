#!/usr/bin/env bash
set -euo pipefail

# CI-only probe: can a relay in an existing rootless Podman workspace's network
# namespace accept host TCP with an explicit loopback-only host binding?
root=$(cd -- "$(dirname -- "$0")/.." && pwd)
workspace=${1:?workspace name required}
podman_cmd=${PODMAN:-podman}
source "$root/lib/defaults.sh"
image=$B9R_DEFAULT_FORWARD_IMAGE
suffix="${GITHUB_RUN_ID:-local}-$$"
listener="b9r-podman-probe-listener-$suffix"
relay="b9r-podman-probe-relay-$suffix"
target_port=18080
relay_port=$(shuf -i 20000-45000 -n 1)
run_output=$(mktemp)
relay_started=false

cleanup() {
    "$podman_cmd" rm -f "$relay" "$listener" >/dev/null 2>&1 || :
    rm -f -- "$run_output"
}
trap cleanup EXIT INT TERM

workspace_id=$("$podman_cmd" inspect --type container --format '{{.Id}}' "$workspace")
[[ $workspace_id =~ ^[0-9a-f]{64}$ ]]
printf 'Podman version: '
"$podman_cmd" version --format '{{.Client.Version}}'
printf 'Network backend: '
"$podman_cmd" info --format '{{.Host.NetworkBackend}}'
printf 'Podman host networking details: '
"$podman_cmd" info --format '{{json .Host}}'
rootless=$("$podman_cmd" info --format '{{.Host.Security.Rootless}}')
printf 'Rootless: %s\n' "$rootless"
[[ $rootless == true ]]
printf 'Workspace ID: %s\n' "$workspace_id"
"$podman_cmd" inspect --format 'Workspace network mode={{.HostConfig.NetworkMode}} IP={{.NetworkSettings.IPAddress}} Networks={{json .NetworkSettings.Networks}}' "$workspace"

# Both services join the already-running workspace namespace; neither changes
# its network membership. The listener has no host publication.
"$podman_cmd" run --detach --name "$listener" --network "container:$workspace_id" \
    "$image" "TCP-LISTEN:$target_port,reuseaddr,fork" EXEC:/bin/cat >/dev/null

printf 'Workspace-name DNS probe (informational):\n'
if "$podman_cmd" run --rm --network "container:$workspace_id" \
    --entrypoint nslookup "$image" "$workspace"; then
    printf 'Workspace name resolves inside shared network namespace.\n'
else
    printf 'Workspace name did not resolve inside shared network namespace.\n'
fi

# Explicitly request loopback-only host binding. Never probe with an implicit
# host binding: a successful test must not expose the port to LAN interfaces.
if "$podman_cmd" run --detach --name "$relay" --network "container:$workspace_id" \
    --publish "127.0.0.1:$relay_port:$relay_port/tcp" \
    "$image" "TCP-LISTEN:$relay_port,reuseaddr,fork" "TCP:127.0.0.1:$target_port" \
    >"$run_output" 2>&1; then
    relay_started=true
    printf 'Relay start accepted explicit 127.0.0.1:%s/tcp publication.\n' "$relay_port"
    port_mapping=$("$podman_cmd" port "$relay" "$relay_port/tcp" 2>&1 || :)
    if [[ -n $port_mapping ]]; then
        printf 'Podman port mapping: %s\n' "$port_mapping"
    else
        printf 'NO-MAPPING: Podman registered no host port mapping.\n'
    fi
    sockets=$(ss -H -ltn "sport = :$relay_port" || :)
    if [[ -n $sockets ]]; then
        printf 'Host listening socket: %s\n' "$sockets"
    else
        printf 'NO-HOST-SOCKET: no host listener exists on %s/tcp.\n' "$relay_port"
    fi
    printf 'Relay state and network mode: '
    "$podman_cmd" inspect --format '{{.State.Status}} {{.HostConfig.NetworkMode}} {{json .NetworkSettings.Ports}}' "$relay" || :
else
    printf 'NO-PASS: Podman rejected the shared-network relay with loopback publication:\n'
    cat "$run_output"
fi

if [[ $relay_started == true ]]; then
    python3 - "$relay_port" <<'PY'
import socket
import sys
import time

port = int(sys.argv[1])
reachable = False
last_error = None
for attempt in range(30):
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=2) as client:
            client.settimeout(3)
            client.sendall(b"podman-relay-probe\n")
            assert client.makefile("rb").readline() == b"podman-relay-probe\n"
        reachable = True
        break
    except (OSError, AssertionError) as error:
        last_error = error
        time.sleep(0.5)
if reachable:
    print(f"PASS: host loopback TCP echo succeeded on {port}/tcp")
else:
    print(f"NO-PASS: host loopback TCP echo unavailable on {port}/tcp: {last_error}")
PY
    "$podman_cmd" logs "$relay" || :
fi

"$podman_cmd" rm -f "$relay" "$listener" >/dev/null 2>&1 || :
trap - EXIT INT TERM
[[ $("$podman_cmd" inspect --type container --format '{{.Id}}' "$workspace") == "$workspace_id" ]]
if "$podman_cmd" inspect "$relay" >/dev/null 2>&1 || "$podman_cmd" inspect "$listener" >/dev/null 2>&1; then
    printf 'Probe cleanup left an owned helper container.\n' >&2
    exit 1
fi
rm -f -- "$run_output"
