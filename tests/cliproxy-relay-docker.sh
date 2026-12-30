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
scratch=$(mktemp -d)
relay_id=
conflict_project="$project-conflict"
cleanup() {
    if [[ -n $relay_id ]]; then engine_proxy_relay_remove '' "$relay_id" >/dev/null 2>&1 || :; fi
    B9R_RELAY_BIND=127.0.0.1:12345 engine_compose_project '' "$file" "$conflict_project" 30s down >/dev/null 2>&1 || :
    B9R_RELAY_BIND=127.0.0.1:12345 engine_compose_project '' "$file" "$project" 30s down >/dev/null 2>&1 || :
    docker rm -f "$backend" >/dev/null 2>&1 || :
    docker network rm "$B9R_RELAY_WORKSPACE_NETWORK" "$B9R_RELAY_EGRESS_NETWORK" >/dev/null 2>&1 || :
    rm -rf -- "$scratch"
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
# Start with the generated old name, as on an existing installation.
legacy_file="$scratch/compose-relay.yaml"
awk '!/^    container_name:/' "$file" >"$legacy_file"
engine_proxy_relay_up '' "$legacy_file" "$project" "$B9R_RELAY_IMAGE" "$B9R_RELAY_BIND" "$B9R_RELAY_TARGET" 20
relay_id=$(engine_proxy_relay_find '' "$project")
relay_record=$(engine_proxy_relay_inspect '' "$relay_id")
read -r relay_id relay_state relay_owner <<<"$relay_record"
[[ $relay_state == running && $relay_owner == cliproxyapi ]]
[[ $(engine_proxy_relay_ports '' "$relay_id" active) == "$B9R_RELAY_BIND -> 8317/tcp" ]]

probe_echo() {
    local port=$1 response=
    for attempt in {1..20}; do
        if response=$(timeout 2 bash -c 'exec 3<>/dev/tcp/127.0.0.1/"$1"; printf "relay-ok\\n" >&3; IFS= read -r -t 1 line <&3; printf "%s" "$line"' _ "$port" 2>/dev/null); then
            [[ $response == relay-ok ]] && return 0
        fi
        sleep 1
    done
    return 1
}

# Another relay must not be able to claim the active host binding.
probe_echo "$port"
if engine_proxy_relay_up '' "$file" "$conflict_project" "$B9R_RELAY_IMAGE" "$B9R_RELAY_BIND" "$B9R_RELAY_TARGET" 20; then
    printf 'A second relay accepted an occupied host port.\n' >&2
    exit 1
fi
engine_compose_project '' "$file" "$conflict_project" 30s down
probe_echo "$port"

# Reconcile on the same host port. Compose must replace the owned relay
# rather than create a second service or leave the old bind behind.
backend_id=$(docker container inspect --format '{{.Id}}' "$backend")
legacy_id=$relay_id
[[ $(docker container inspect --format '{{.Name}}' "$legacy_id") == "/$project-relay-1" ]]
engine_proxy_relay_up '' "$file" "$project" "$B9R_RELAY_IMAGE" "$B9R_RELAY_BIND" "$B9R_RELAY_TARGET" 20
relay_id=$(engine_proxy_relay_find '' "$project")
[[ $relay_id != "$legacy_id" ]]
[[ $(docker container inspect --format '{{.Name}}' "$relay_id") == "/$project-1" ]]
[[ $(engine_proxy_relay_ports '' "$relay_id" active) == "$B9R_RELAY_BIND -> 8317/tcp" ]]
if docker container inspect "$legacy_id" >/dev/null 2>&1; then
    printf 'Compose left the old relay behind.\n' >&2
    exit 1
fi
probe_echo "$port"

# Continue exercising publish/unpublish after the name change.
if engine_proxy_relay_remove '' "$backend_id" 2>/dev/null; then
    printf 'Relay adapter removed a container without its ownership label.\n' >&2
    exit 1
fi
docker container inspect "$backend" >/dev/null
previous_port=$port
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')
export B9R_RELAY_BIND="127.0.0.1:$port"
engine_proxy_relay_up '' "$file" "$project" "$B9R_RELAY_IMAGE" "$B9R_RELAY_BIND" "$B9R_RELAY_TARGET" 20
relay_id=$(engine_proxy_relay_find '' "$project")
relay_record=$(engine_proxy_relay_inspect '' "$relay_id")
read -r relay_id relay_state relay_owner <<<"$relay_record"
[[ $(engine_proxy_relay_ports '' "$relay_id" active) == "$B9R_RELAY_BIND -> 8317/tcp" ]]
probe_echo "$port"
if timeout 2 bash -c 'exec 3<>/dev/tcp/127.0.0.1/"$1"' _ "$previous_port" 2>/dev/null; then
    printf 'Compose left the old Socat host port published.\n' >&2
    exit 1
fi
[[ $(docker container inspect --format '{{.Id}}' "$backend") == "$backend_id" ]]
engine_proxy_relay_remove '' "$relay_id"
if docker container inspect "$relay_id" >/dev/null 2>&1; then
    printf 'Relay adapter did not remove the owned relay.\n' >&2
    exit 1
fi
relay_id=
printf 'Socat relay was replaced under its shorter name, forwarded TCP, changed its bind, and was removed.\n'
