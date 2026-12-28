#!/usr/bin/env bash

engine_command=docker
engine_refresh_pull_arg=--pull
engine_runtime_format='{{if eq (index .Config.Labels "dev.baibysitter.runtime") "builtin"}}builtin{{else}}{{.HostConfig.Runtime}}{{end}}'
source "$(dirname -- "${BASH_SOURCE[0]}")/oci.sh"

engine_workspace_network_name=b9r-workspaces
engine_proxy_port_host_field=HostIp
engine_proxy_checks_replacement=true
engine_proxy_network_args=(--network name=b9r-internet-bridge,gw-priority=1 --network b9r-workspaces
    --sysctl net.ipv4.ip_forward=0)

# Optional Docker socket. Pin the command when the caller has verified a socket.
engine_cli_args() {
    engine_cli=("$engine_command")
    if [[ -n ${1-} ]]; then
        engine_cli=(env -u DOCKER_HOST -u DOCKER_CONTEXT "$engine_command" --host "$1")
    fi
}

# Print the selected system socket, or nothing for other connections.
engine_standard_local_endpoint() {
    local endpoint
    case ${DOCKER_HOST-} in
        ''|unix:///run/docker.sock|unix:///var/run/docker.sock) ;;
        *) return 0 ;;
    esac
    endpoint=$(timeout --foreground --kill-after=5s 10s "$engine_command" context inspect \
        --format '{{.Endpoints.docker.Host}}') || return
    case "$endpoint" in
        unix:///var/run/docker.sock|unix:///run/docker.sock) printf '%s\n' "$endpoint" ;;
    esac
}

# Optional pinned socket. Prepare both bridges before creating the proxy.
engine_prepare_proxy_network() {
    engine_ensure_workspace_network "${1-}" >/dev/null &&
        engine_ensure_egress_network "${1-}" >/dev/null
}

# Docker network command through the connection chosen by the bridge operation.
engine_docker_network() {
    timeout --foreground --kill-after=2s 15s "${engine_cli[@]}" network "$@"
}

# $1: pinned socket (or empty); $2: network name; $3: inspect template;
# $4: expected suffix; $5: role.
# Remaining flags are passed to network create. Prints the owned bridge ID.
engine_ensure_docker_bridge() {
    local socket=$1 name=$2 format=$3 expected=$4 role=$5 details names id
    local -a engine_cli
    engine_cli_args "$socket"
    shift 5
    if ! details=$(engine_docker_network inspect --format "$format" "$name" 2>/dev/null); then
        names=$(engine_docker_network ls --format '{{.Name}}') || return
        if ! grep -Fxq -- "$name" <<<"$names"; then
            # Reinspect after create, including after a concurrent create.
            engine_docker_network create --driver bridge --label "dev.baibysitter.network=$role" "$@" "$name" >/dev/null || :
        fi
        details=$(engine_docker_network inspect --format "$format" "$name") || return
    fi
    id=${details%% *}
    if [[ ! $id =~ ^[0-9a-f]{64}$ || $details != "$id $expected" ]]; then
        printf 'b9r: Docker network "%s" does not match the required bridge configuration.\n' "$name" >&2
        return 1
    fi
    printf '%s\n' "$id"
}

# Optional pinned Docker socket; ensure the owned internal bridge.
engine_ensure_workspace_network() {
    local format='{{.Id}} {{.Name}} {{.Scope}} {{.Driver}} {{.Internal}} {{.EnableIPv6}} {{index .Labels "dev.baibysitter.network"}}'
    format+=' {{index .Options "com.docker.network.bridge.enable_icc"}} {{index .Options "com.docker.network.bridge.enable_ip_masquerade"}} {{index .Options "com.docker.network.bridge.gateway_mode_ipv4"}}'
    engine_ensure_docker_bridge "${1-}" "$engine_workspace_network_name" "$format" \
        "$engine_workspace_network_name local bridge true false workspace true false isolated" workspace \
        --internal --ipv6=false --opt com.docker.network.bridge.enable_icc=true \
        --opt com.docker.network.bridge.enable_ip_masquerade=false \
        --opt com.docker.network.bridge.gateway_mode_ipv4=isolated
}

# Optional pinned Docker socket; ensure the owned bridge for service egress.
engine_ensure_egress_network() {
    engine_ensure_docker_bridge "${1-}" b9r-internet-bridge \
        '{{.Id}} {{.Scope}} {{.Driver}} {{.Internal}} {{index .Labels "dev.baibysitter.network"}}' \
        'local bridge false egress' egress
}

# $1: exact Docker runtime name. Returns 0 if advertised, 1 if absent, or 2
# if the daemon query fails; no stdout.
engine_has_runtime() {
    local runtimes
    # Older Docker clients can report a connection error and still exit zero
    # when a format is provided. A server version confirms a daemon response.
    runtimes=$(engine_info --format '{{if .ServerVersion}}{{println "server"}}{{range $name, $value := .Runtimes}}{{println $name}}{{end}}{{end}}') ||
        return
    case "$runtimes" in
        server) return 1 ;;
        server$'\n'*) grep -Fxq -- "$1" <<<"${runtimes#*$'\n'}" ;;
        *) engine_info_error ;;
    esac
}

# $1: Docker runtime name. Returns the same status as engine_has_runtime,
# with an stderr diagnostic if the runtime is absent.
engine_require_runtime() {
    local status
    if engine_has_runtime "$1"; then return 0; else status=$?; fi
    if (( status == 1 )); then
        printf 'b9r: Docker does not advertise %s. Configure the runtime on the execution host.\n' "$1" >&2
    fi
    return "$status"
}

# $1: Dockerfile path under images/ID. Prints the full sha256: image ID.
engine_build_image() {
    local image
    image=$(engine_build_catalog_image "$1") || return
    printf 'sha256:%s\n' "$image"
}

source "$(dirname -- "${BASH_SOURCE[0]}")/docker-forward.sh"
