#!/usr/bin/env bash

engine_command=docker
engine_refresh_pull_arg=--pull
engine_runtime_format='{{if eq (index .Config.Labels "dev.baibysitter.runtime") "builtin"}}builtin{{else}}{{.HostConfig.Runtime}}{{end}}'
source "$(dirname -- "${BASH_SOURCE[0]}")/oci.sh"

engine_workspace_network_name=b9r-workspaces

# Docker network command through the connection chosen by the bridge operation.
engine_docker_network() {
    timeout --foreground --kill-after=2s 15s "${network_command[@]}" network "$@"
}

# Optional Docker socket. Ensures the owned outbound bridge and prints its ID.
# Refuses a conflicting network rather than adopting it or changing its policy.
engine_ensure_workspace_network() {
    local name=$engine_workspace_network_name details names id
    local -a network_command=(docker)
    if [[ -n ${1-} ]]; then
        network_command=(env -u DOCKER_HOST -u DOCKER_CONTEXT docker --host "$1")
    fi
    local format='{{.Id}} {{.Name}} {{.Scope}} {{.Driver}} {{.Internal}} {{index .Labels "dev.baibysitter.network"}}'
    format+=' {{index .Options "com.docker.network.bridge.enable_icc"}} {{index .Options "com.docker.network.bridge.enable_ip_masquerade"}}'
    if ! details=$(engine_docker_network inspect --format "$format" "$name" 2>/dev/null); then
        names=$(engine_docker_network ls --format '{{.Name}}') || return
        if ! grep -Fxq -- "$name" <<<"$names"; then
            # Verify again even if a concurrent invocation created the network first.
            engine_docker_network create --driver bridge --label dev.baibysitter.network=workspace \
                --opt com.docker.network.bridge.enable_icc=true \
                --opt com.docker.network.bridge.enable_ip_masquerade=true "$name" >/dev/null || :
        fi
        details=$(engine_docker_network inspect --format "$format" "$name") || return
    fi
    id=${details%% *}
    if [[ ! $id =~ ^[0-9a-f]{64}$ || $details != "$id $name local bridge false workspace true true" ]]; then
        printf 'b9r: %s is not a managed outbound workspace bridge.\n' "$name" >&2
        return 1
    fi
    printf '%s\n' "$id"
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
