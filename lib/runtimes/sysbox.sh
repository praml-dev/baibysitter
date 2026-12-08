#!/usr/bin/env bash

runtime_name() {
    printf '%s\n' sysbox-runc
}

runtime_require_available() {
    engine_require_runtime "$(runtime_name)"
}
