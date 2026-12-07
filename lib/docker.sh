#!/usr/bin/env bash

runtime=sysbox-runc
label=dev.baibysitter.managed

fail() { printf 'b9r: %s\n' "$*" >&2; exit 1; }

valid_name() {
    [[ $1 =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ ]] || fail "invalid environment name: $1"
}

container_id() {
    local details id actual_runtime managed
    valid_name "$1"
    details=$(docker inspect --type container --format \
        '{{.Id}} {{.HostConfig.Runtime}} {{index .Config.Labels "dev.baibysitter.managed"}}' "$1") ||
        fail "cannot inspect environment $1"
    read -r id actual_runtime managed <<<"$details"
    [[ $id =~ ^[0-9a-f]{64}$ && $actual_runtime == "$runtime" && $managed == true ]] ||
        fail "$1 is not a b9r-managed Sysbox environment"
    printf '%s\n' "$id"
}
