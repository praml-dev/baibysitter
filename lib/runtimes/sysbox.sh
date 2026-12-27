#!/usr/bin/env bash

# No arguments. Prints sysbox-runc, the Docker runtime identifier for Sysbox.
runtime_name() {
    printf '%s\n' sysbox-runc
}

# No arguments. Returns 0 if Docker advertises sysbox-runc, 1 if absent, or 2
# if the daemon query fails. Requires the Docker adapter.
runtime_require_available() {
    engine_require_runtime "$(runtime_name)"
}

# No arguments. This runtime requires a ready workspace Docker daemon.
runtime_dind_required() { return 0; }
