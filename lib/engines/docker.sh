#!/usr/bin/env bash

engine_command=docker
engine_runtime_format='{{if eq (index .Config.Labels "dev.baibysitter.runtime") "builtin"}}builtin{{else}}{{.HostConfig.Runtime}}{{end}}'
source "$(dirname -- "${BASH_SOURCE[0]}")/oci.sh"

engine_has_runtime() {
    local runtimes
    # Older Docker clients can report a connection error and still exit zero
    # when a format is provided. A server version confirms a daemon response.
    runtimes=$(engine_info --format '{{if .ServerVersion}}{{println "server"}}{{range $name, $value := .Runtimes}}{{println $name}}{{end}}{{end}}') ||
        return
    case "$runtimes" in
        server) return 1 ;;
        server
}

engine_require_runtime() {
    local status
    if engine_has_runtime "$1"; then return 0; else status=$?; fi
    if (( status == 1 )); then
        printf 'b9r: Docker does not advertise %s. Configure the runtime on the execution host.\n' "$1" >&2
    fi
    return "$status"
}

engine_build_image() {
    local image
    image=$(docker build --quiet - <"$1") || return
    if [[ ! $image =~ ^sha256:[0-9a-f]{64}$ ]]; then
        printf 'b9r: Docker did not return an image ID.\n' >&2
        return 1
    fi
    printf '%s\n' "$image"
}
\n'*) grep -Fxq -- "$1" <<<"${runtimes#*
}

engine_require_runtime() {
    local status
    if engine_has_runtime "$1"; then return 0; else status=$?; fi
    if (( status == 1 )); then
        printf 'b9r: Docker does not advertise %s. Configure the runtime on the execution host.\n' "$1" >&2
    fi
    return "$status"
}

engine_build_image() {
    local image
    image=$(docker build --quiet - <"$1") || return
    if [[ ! $image =~ ^sha256:[0-9a-f]{64}$ ]]; then
        printf 'b9r: Docker did not return an image ID.\n' >&2
        return 1
    fi
    printf '%s\n' "$image"
}
\n'}" ;;
        *) engine_info_error ;;
    esac
}

engine_require_runtime() {
    local status
    if engine_has_runtime "$1"; then return 0; else status=$?; fi
    if (( status == 1 )); then
        printf 'b9r: Docker does not advertise %s. Configure the runtime on the execution host.\n' "$1" >&2
    fi
    return "$status"
}

engine_build_image() {
    local image
    image=$(docker build --quiet - <"$1") || return
    if [[ ! $image =~ ^sha256:[0-9a-f]{64}$ ]]; then
        printf 'b9r: Docker did not return an image ID.\n' >&2
        return 1
    fi
    printf '%s\n' "$image"
}
