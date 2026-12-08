#!/usr/bin/env bash

runtime_name() {
    printf '%s\n' runsc
}

runtime_require_available() {
    if ! engine_has_runtime "$(runtime_name)"; then
        printf 'b9r: Docker does not advertise runsc. Configure gVisor on the execution host.\n' >&2
        return 1
    fi
}
