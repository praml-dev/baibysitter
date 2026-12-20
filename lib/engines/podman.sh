#!/usr/bin/env bash

engine_command=podman
engine_runtime_format='{{index .Config.Labels "dev.baibysitter.runtime"}}'
source "$(dirname -- "${BASH_SOURCE[0]}")/oci.sh"

# $1: Dockerfile path. Builds with its directory as context and prints the
# bare image ID (without the sha256: prefix).
engine_build_image() {
    engine_build_with_progress --file "$1" "${1%/*}"
}
