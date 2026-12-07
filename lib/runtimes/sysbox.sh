#!/usr/bin/env bash

runtime_name() {
    printf '%s\n' sysbox-runc
}

runtime_require_available() {
    local name
    name=$(runtime_name)
    if ! engine_has_runtime "$name"; then
        printf 'b9r: the engine does not advertise %s. Configure Sysbox on the execution host.\n' "$name" >&2
        return 1
    fi
}
