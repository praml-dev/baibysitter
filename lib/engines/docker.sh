#!/usr/bin/env bash

engine_command=docker
engine_runtime_format='{{if eq (index .Config.Labels "dev.baibysitter.runtime") "builtin"}}builtin{{else}}{{.HostConfig.Runtime}}{{end}}'
source "$(dirname -- "${BASH_SOURCE[0]}")/oci.sh"

engine_has_runtime() {
    local runtimes
    runtimes=$(docker info --format '{{range $name, $value := .Runtimes}}{{println $name}}{{end}}') ||
        return
    grep -Fxq -- "$1" <<<"$runtimes"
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
