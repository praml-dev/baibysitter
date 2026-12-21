#!/usr/bin/env bash
set -euo pipefail

proxy_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$proxy_dir/../../lib/defaults.sh"
proxy_name=b9r-proxy-llm
proxy_volume=b9r-proxy-llm-data
proxy_image=$B9R_DEFAULT_CLIPROXY_IMAGE:$B9R_DEFAULT_CLIPROXY_VERSION
proxy_label=dev.baibysitter.proxy=cliproxyapi
proxy_label_format='{{index .Labels "dev.baibysitter.proxy"}}'

# Args: message words. Prints them with the proxy name to stderr and returns 1.
proxy_error() { printf 'b9r: %s: %s\n' "$proxy_name" "$*" >&2; return 1; }

# $1: GNU timeout duration (e.g. 10s); $2 onward: arguments for $engine.
proxy_engine() {
    local duration=$1
    shift
    timeout --foreground --kill-after=5s "$duration" "$engine" "$@"
}

# Sets $proxy_id and $proxy_state. An absent container is not an engine error.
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

    names=$(proxy_engine 10s container ls --all --format '{{.Names}}') || return
    if grep -Fxq -- "$proxy_name" <<<"$names"; then
        proxy_error 'could not inspect the existing container'
    fi
}

# $1: inspect port map. Prints one mapping per line, without reading config.
proxy_ports() {
    local host_ip=HostIp
    if [[ $engine == podman ]]; then host_ip=HostIP; fi
    proxy_engine 10s container inspect --format \
        "{{range \$port, \$bindings := $1}}{{range \$bindings}}{{printf \"%s:%s -> %s\\n\" .$host_ip .HostPort \$port}}{{end}}{{end}}" \
        "$proxy_id"
}

# $1: requested bind (empty for default). Prints the bind for a NEW proxy.
proxy_select_publish() {
    local requested=$1 endpoint
    if [[ $requested == none ]]; then return 0; fi
    if [[ $engine == docker ]]; then
        # Never publish if DOCKER_HOST or the selected context points elsewhere.
        case ${DOCKER_HOST-} in
            ''|unix:///run/docker.sock|unix:///var/run/docker.sock)
                endpoint=$(proxy_engine 10s context inspect --format '{{.Endpoints.docker.Host}}') || return
                case "$endpoint" in
                    unix:///var/run/docker.sock|unix:///run/docker.sock)
                        printf '%s\n' "${requested:-127.0.0.1:8317}"
                        return ;;
                esac ;;
        esac
    fi
    if [[ -n $requested ]]; then
        proxy_error 'host publication is only supported on the standard local Docker socket; use --publish none'
    fi
}

# Checks ownership, then seeds the config before a service container can start.
# Retrying after a pull, seed, or create failure cannot overwrite an existing config.
proxy_prepare_volume() {
    local owner names
    if ! owner=$(proxy_engine 10s volume inspect --format "$proxy_label_format" \
        "$proxy_volume" 2>/dev/null); then
        names=$(proxy_engine 10s volume ls --format '{{.Name}}') || return
        if grep -Fxq -- "$proxy_volume" <<<"$names"; then
            proxy_error 'could not inspect the existing data volume'; return
        fi
        proxy_engine 10s volume create --label "$proxy_label" "$proxy_volume" >/dev/null || return
        owner=$(proxy_engine 10s volume inspect --format "$proxy_label_format" "$proxy_volume") || return
    fi
    if [[ $owner != cliproxyapi ]]; then
        proxy_error "volume $proxy_volume is already in use"; return
    fi

    if ! proxy_engine 180s container run --rm --interactive --network none \
        --mount "type=volume,source=$proxy_volume,target=/data" \
        --entrypoint /bin/bash "$proxy_image" -ec '
            config=/data/config.yaml
            if [ -e "$config" ] || [ -L "$config" ]; then
                [ -f "$config" ] && [ -s "$config" ]
                exit $?
            fi
            umask 077
            mkdir -p /data/auth
            stage=$(mktemp /data/.b9r-config.XXXXXXXX)
            trap '\''rm -f -- "$stage"'\'' EXIT
            key=$(od -An -N32 -tx1 /dev/urandom | tr -d "[:space:]")
            [ "${#key}" -eq 64 ]
            while IFS= read -r line || [ -n "$line" ]; do
                printf "%s\n" "${line//\#INSERT_API_KEY_HERE/$key}"
            done >"$stage"
            [ -s "$stage" ]
            # Atomically install without replacing a config from another invocation.
            ln -T -- "$stage" "$config"
        ' <"$proxy_dir/config-template.yaml"; then
        proxy_error 'could not initialize or reuse the proxy config; no service container was started'
    fi
}

# $1: requested bind. Creates a stopped proxy and sets $proxy_id on success.
proxy_create() {
    local network bind
    local options=()
    bind=$(proxy_select_publish "$1") || return
    if [[ -n $bind ]]; then options+=(--publish "$bind:8317/tcp"); fi
    if [[ $engine == docker ]]; then
        source "$proxy_dir/../../lib/engines/docker.sh"
        network=$(engine_ensure_workspace_network) || return
        options+=(--network "$network")
    fi
    proxy_prepare_volume || return

    printf 'Creating %s (%s)…\n' "$proxy_name" "$proxy_image" >&2
    proxy_id=$(proxy_engine 180s container create \
        --name "$proxy_name" --label "$proxy_label" --restart unless-stopped "${options[@]}" \
        --mount "type=volume,source=$proxy_volume,target=/data" --env MANAGEMENT_PASSWORD= \
        --entrypoint /CLIProxyAPI/CLIProxyAPI "$proxy_image" --config /data/config.yaml)
}

# $1: timeout for a TCP readiness check inside the managed container.
# Does not read credentials or test provider sign-in.
proxy_probe() {
    proxy_engine 20s container exec "$proxy_id" timeout "$1" bash -c '
        until (: </dev/tcp/127.0.0.1/8317) 2>/dev/null; do sleep 1; done
    ' >/dev/null 2>&1
}

# $1: requested bind. Starts/reuses without replacing existing wiring or data.
proxy_setup() {
    local lock_fd actual expected=
    exec {lock_fd}<"$proxy_dir" || return
    flock -n "$lock_fd" || { proxy_error 'another proxy setup is in progress'; return; }
    proxy_inspect || return
    if [[ $proxy_state != missing && -n $1 ]]; then
        if [[ $1 != none ]]; then expected="$1 -> 8317/tcp"; fi
        actual=$(proxy_ports .HostConfig.PortBindings) || return
        if [[ $actual != "$expected" ]]; then
            proxy_error 'requested --publish conflicts with existing bindings; run b9r llm-proxy status'; return
        fi
    fi
    case "$proxy_state" in
        missing) proxy_create "$1" || return ;;
        created|exited|stopped|configured|running) ;;
        *) proxy_error "container is $proxy_state"; return ;;
    esac
    if [[ $proxy_state != running ]]; then
        proxy_engine 30s container start "$proxy_id" >/dev/null || return
    fi
    proxy_probe 15s || { proxy_error 'port 8317 did not become ready'; return; }
    printf '%s is running.\n' "$proxy_name"
}

# No arguments. Never starts or configures anything; absent proxy is optional.
proxy_status() {
    local bindings port_map=.HostConfig.PortBindings
    proxy_inspect || return
    if [[ $proxy_state == missing ]]; then
        printf '%s: unconfigured (optional); run b9r llm-proxy setup to opt in.\n' "$proxy_name"
        return
    fi
    if [[ $proxy_state == running ]]; then port_map=.NetworkSettings.Ports; fi
    bindings=$(proxy_ports "$port_map") || return
    if [[ -n $bindings ]]; then
        printf '%s host publication:\n%s\n' "$proxy_name" "$bindings"
    else
        printf '%s: no host publication.\n' "$proxy_name"
    fi
    [[ $proxy_state == running ]] || { proxy_error "container is $proxy_state; run b9r llm-proxy setup"; return; }
    proxy_probe 2s || { proxy_error 'container is running but port 8317 is not ready'; return; }
    printf '%s is running (port 8317 ready).\n' "$proxy_name"
}

case "$#:${1-}:${2-}" in
    3:setup:docker|3:setup:podman) engine=$2; proxy_setup "$3" ;;
    2:status:docker|2:status:podman) engine=$2; proxy_status ;;
    *) printf 'b9r: proxy requires the Docker or Podman engine.\n' >&2; exit 2 ;;
esac
