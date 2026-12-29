#!/usr/bin/env bash

# Select a supported OCI runtime by its public configuration name.
# Args: sysbox, runsc, or runc.
runtime_select() {
    case "${1-}" in
        sysbox) runtime_selected_name=sysbox-runc; runtime_selected_dind=true ;;
        runsc) runtime_selected_name=runsc; runtime_selected_dind=true ;;
        runc) runtime_selected_name=runc; runtime_selected_dind=false ;;
        *) printf 'b9r: unsupported runtime: %s\n' "${1-}" >&2; return 2 ;;
    esac
}

runtime_name() { printf '%s\n' "$runtime_selected_name"; }
runtime_require_available() {
    engine_require_runtime "$runtime_selected_name"
}
runtime_dind_required() { [[ $runtime_selected_dind == true ]]; }
