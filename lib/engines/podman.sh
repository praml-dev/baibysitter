#!/usr/bin/env bash

engine_command=podman
engine_runtime_format='{{index .Config.Labels "dev.baibysitter.runtime"}}'
source "$(dirname -- "${BASH_SOURCE[0]}")/oci.sh"

# $1: Dockerfile path. Builds with its directory as context and prints the
# bare image ID (without the sha256: prefix).
engine_build_image() {
    local image
    image=$(podman build --quiet --file "$1" "${1%/*}") || return
    if [[ ! $image =~ ^(sha256:)?[0-9a-f]{64}$ ]]; then
        printf 'b9r: Podman did not return an image ID.\n' >&2
        return 1
    fi
    printf '%s\n' "${image#sha256:}"
}
