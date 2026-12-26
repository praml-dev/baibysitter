#!/usr/bin/env bash

engine_command=podman
engine_refresh_pull_arg=--pull=always
engine_runtime_format='{{index .Config.Labels "dev.baibysitter.runtime"}}'
source "$(dirname -- "${BASH_SOURCE[0]}")/oci.sh"

# $1: Dockerfile path under images/ID. Prints the bare image ID.
engine_build_image() {
    engine_build_catalog_image "$1"
}
