#!/usr/bin/env bash

# No arguments. Succeeds with empty stdout to select the engine's default runtime.
runtime_name() { :; }

# No arguments. Returns the sourced engine adapter's info status (0 on success,
# 2 on failure) without printing info to stdout.
runtime_require_available() {
    engine_info >/dev/null
}

# No arguments. DinD is best effort.
runtime_dind_required() { return 1; }
