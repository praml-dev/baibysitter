#!/usr/bin/env bash

engine_command=podman
engine_refresh_pull_arg=--pull=always
engine_runtime_format='{{index .Config.Labels "dev.baibysitter.runtime"}}'
source "$(dirname -- "${BASH_SOURCE[0]}")/oci.sh"

engine_proxy_port_host_field=HostIP
engine_proxy_checks_replacement=false
engine_proxy_network_args=()

engine_prepare_proxy_network() { :; }

# $1: Dockerfile path under images/ID. Prints the bare image ID.
engine_build_image() {
    engine_build_catalog_image "$1"
}
