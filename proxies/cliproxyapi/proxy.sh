#!/usr/bin/env bash
set -euo pipefail

proxy_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$proxy_dir/loopback.sh"

proxy_name=b9r-proxy-llm
proxy_volume=b9r-proxy-llm-data
proxy_image=docker.io/eceasy/cli-proxy-api:v8.1.19
proxy_label=dev.baibysitter.proxy=cliproxyapi
proxy_label_format='{{index .Labels "dev.baibysitter.proxy"}}'

# Args: message words. Prints them with the proxy name to stderr and returns 1.
proxy_error() { printf 'b9r: %s: %s\n' "$proxy_name" "$*" >&2; return 1; }

# $1: GNU timeout duration (e.g. 10s); $2 onward: arguments for $engine.
# Forwards command streams and returns timeout's status.
proxy_engine() {
    local duration=$1
    shift
    timeout --foreground --kill-after=5s "$duration" "$engine" "$@"
}

# No arguments. Sets $proxy_id and $proxy_state from the managed container,
# or leaves an empty ID and state missing if absent. Fails on name conflicts
# or engine errors that prevent determining the state.
proxy_inspect() {
    local details names owner
    proxy_id=
    proxy_state=missing
    if details=$(proxy_engine 10s container inspect --format \
        '{{.Id}} {{.State.Status}} {{index .Config.Labels "dev.baibysitter.proxy"}}' \
        "$proxy_name" 2>/dev/null); then
        read -r proxy_id proxy_state owner <<<"$details"
        [[ $owner == cliproxyapi ]] || proxy_error 'the container name is already in use'
        return
    fi

    # Distinguish an absent container from an inaccessible engine or an inspect error.
    names=$(proxy_engine 10s container ls --all --format '{{.Names}}') || return
    if grep -Fxq -- "$proxy_name" <<<"$names"; then
        proxy_error 'could not inspect the existing container'
    fi
}

# No arguments. Creates $proxy_volume if needed and checks its ownership
# label. Returns nonzero if the volume cannot be prepared or is not owned.
proxy_prepare_volume() {
    local owner
    if ! owner=$(proxy_engine 10s volume inspect --format "$proxy_label_format" \
        "$proxy_volume" 2>/dev/null); then
        proxy_engine 10s volume create --label "$proxy_label" "$proxy_volume" >/dev/null ||
            return
        owner=$(proxy_engine 10s volume inspect --format "$proxy_label_format" "$proxy_volume") ||
            return
    fi
    [[ $owner == cliproxyapi ]] || proxy_error "volume $proxy_volume is already in use"
}

# No arguments. Prepares the data volume and creates a stopped proxy container.
# Stores the new container ID in $proxy_id on success.
proxy_create() {
    local bootstrap
    local options=()
    if [[ -n $proxy_network ]]; then options+=(--network "$proxy_network"); fi
    proxy_prepare_volume || return

    # Initialize the engine-local volume from inside the container. Generated
    # credentials stay on the volume and are never passed as engine arguments.
    bootstrap=$(cat <<'BOOTSTRAP'
umask 077
mkdir -p /data/auth
if [ ! -e /data/config.yaml ]; then
    key=$(od -An -N32 -tx1 /dev/urandom | tr -d '[:space:]')
    [ "${#key}" -eq 64 ]
    stage=$(mktemp /data/.config.XXXXXXXX)
    trap 'rm -f -- "$stage"' EXIT
    cat >"$stage" <<CONFIG
server:
  host: ""
  port: 8317
access:
  api-keys:
    - "$key"
management:
  allow-remote: false
  secret-key: ""
  disable-control-panel: true
oauth:
  auth-dir: "/data/auth"
CONFIG
    mv -- "$stage" /data/config.yaml
    trap - EXIT
fi
exec /CLIProxyAPI/CLIProxyAPI --config /data/config.yaml
BOOTSTRAP
)
    printf 'Creating %s (%s)…\n' "$proxy_name" "$proxy_image" >&2
    proxy_id=$(proxy_engine 180s container create \
        --name "$proxy_name" --label "$proxy_label" --restart unless-stopped "${options[@]}" \
        --mount "type=volume,source=$proxy_volume,target=/data" \
        --entrypoint /bin/sh "$proxy_image" -ec "$bootstrap")
}

# No arguments. Connects a running proxy to $proxy_network if it is not attached.
# Leaves the existing container, its volume, and any other networks intact.
proxy_attach_workspace_network() {
    [[ -n $proxy_network ]] || return 0
    local format network_id
    printf -v format '{{with index .NetworkSettings.Networks "%s"}}{{.NetworkID}}{{end}}' "$engine_workspace_network_name"
    network_id=$(proxy_engine 10s container inspect --format "$format" "$proxy_id") || return
    if [[ -z $network_id ]]; then
        proxy_engine 15s network connect "$proxy_network" "$proxy_id"
    elif [[ $network_id != "$proxy_network" ]]; then
        proxy_error "attached to a different $engine_workspace_network_name network"
    fi
}

# No arguments. Creates or starts the managed proxy as needed. Prints a
# success message once its port responds; returns nonzero on failure.
proxy_ensure() {
    proxy_inspect || return
    if [[ $engine == docker ]]; then
        source "$(dirname -- "${BASH_SOURCE[0]}")/../../lib/engines/docker.sh"
        proxy_network=$(engine_ensure_workspace_network) || return
    fi
    case "$proxy_state" in
        missing) proxy_create || return ;;
        created|exited|stopped|configured|running) ;;
        *) proxy_error "container is $proxy_state"; return 1 ;;
    esac
    if [[ $proxy_state != running ]]; then
        proxy_engine 30s container start "$proxy_id" >/dev/null || return
    fi
    proxy_attach_workspace_network || return
    if ! proxy_engine 20s container exec "$proxy_id" timeout 15s bash -c '
        until (: </dev/tcp/127.0.0.1/8317) 2>/dev/null; do sleep 1; done
    '; then
        proxy_engine 10s container logs --tail 30 "$proxy_id" >&2 || :
        proxy_error 'port 8317 did not become ready'
        return 1
    fi
    if [[ $engine == docker ]]; then loopback_ensure || return; fi
    printf '%s is running.\n' "$proxy_name"
}

# No arguments. Returns 0 if the managed proxy is running, nonzero otherwise.
# Does not start the proxy or probe its port.
proxy_status() {
    proxy_inspect || return
    [[ $proxy_state == running ]] || proxy_error "container is $proxy_state; run b9r setup"
}

if [[ $# != 2 || ( $2 != docker && $2 != podman ) ]]; then
    printf 'Usage: proxy.sh {ensure|status} {docker|podman}\n' >&2
    exit 2
fi
engine=$2
proxy_network=
case "$1" in
    ensure) proxy_ensure ;;
    status) proxy_status ;;
    *) printf 'Usage: proxy.sh {ensure|status} {docker|podman}\n' >&2; exit 2 ;;
esac
