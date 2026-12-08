#!/usr/bin/env bash

runtime_name() {
    printf '%s\n' runsc
}

runtime_require_available() {
    engine_require_runtime "$(runtime_name)"
}
