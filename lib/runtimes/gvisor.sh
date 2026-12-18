#!/usr/bin/env bash

# No arguments. Prints runsc, the Docker runtime identifier for gVisor.
runtime_name() {
    printf '%s\n' runsc
}

# No arguments. Returns 0 if Docker advertises runsc, 1 if absent, or 2 if
# the daemon query fails. Requires the Docker adapter.
runtime_require_available() {
    engine_require_runtime "$(runtime_name)"
}
