#!/usr/bin/env bash
# Disposable Docker host only. Uses isolated, uniquely named fixtures.
set -euo pipefail
root=$(cd -- "$(dirname -- "$0")/.." && pwd)
source "$root/lib/defaults.sh"
source "$root/lib/engines/docker.sh"
export B9R_RELAY_IMAGE=$B9R_DEFAULT_FORWARD_IMAGE
export B9R_RELAY_TARGET=backend
project="b9r-relay-ci-$$"
export B9R_RELAY_WORKSPACE_NETWORK="$project-workspace"
export B9R_RELAY_EGRESS_NETWORK="$project-egress"
file="$root/proxies/cliproxyapi/compose-relay.yaml"
backend="$project-backend"
cleanup() {
    B9R_RELAY_BIND=127.0.0.1:12345 engine_compose_project '' "$file" "$project" 30s down >/dev/null 2>&1 || :
    docker rm -f "$backend" >/dev/null 2>&1 || :
    docker network rm "$B9R_RELAY_WORKSPACE_NETWORK" "$B9R_RELAY_EGRESS_NETWORK" >/dev/null 2>&1 || :
}
trap cleanup EXIT

# CI cache is opportunistic; pull only when missing.
docker image inspect "$B9R_RELAY_IMAGE" >/dev/null 2>&1 || docker pull "$B9R_RELAY_IMAGE"
docker network create --internal "$B9R_RELAY_WORKSPACE_NETWORK" >/dev/null
docker network create "$B9R_RELAY_EGRESS_NETWORK" >/dev/null
# A simple echo server exercises real bytes through the relay without any
# provider credentials or the CLIProxyAPI image.
docker run -d --name "$backend" --network "$B9R_RELAY_WORKSPACE_NETWORK" \
    --network-alias "$B9R_RELAY_TARGET" "$B9R_RELAY_IMAGE" \
    TCP-LISTEN:8317,reuseaddr,fork EXEC:/bin/cat >/dev/null
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')
export B9R_RELAY_BIND="127.0.0.1:$port"
engine_compose_config '' "$file" "$project"
engine_compose_up '' "$file" "$project" relay 20

# Compose reports a running service; verify the data path independently.
response=
for attempt in {1..20}; do
    if response=$(timeout 2 bash -c 'exec 3<>/dev/tcp/127.0.0.1/"$1"; printf "relay-ok\\n" >&3; IFS= read -r -t 1 line <&3; printf "%s" "$line"' _ "$port" 2>/dev/null); then
        [[ $response == relay-ok ]] && break
    fi
    sleep 1
done
[[ $response == relay-ok ]]
relay_id=$(engine_compose_project '' "$file" "$project" 15s ps --all --quiet relay)
[[ $(docker inspect --format '{{.State.Status}}' "$relay_id") == running ]]
[[ $(docker port "$relay_id" 8317/tcp) == "$B9R_RELAY_BIND" ]]
printf 'Socat Compose relay forwarded TCP on the requested loopback port.\n'
