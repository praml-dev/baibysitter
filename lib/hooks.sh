#!/usr/bin/env bash

# $1: lifecycle phase (directory under hooks/); remaining arguments: optional
# command prefix for invoking hooks. The caller provides the environment and
# closes its lock descriptor before invoking this runner. Exports B9R_HOOK_PHASE.
b9r_run_hooks() (
    local phase=$1 hook
    shift
    export B9R_HOOK_PHASE="$phase"
    shopt -s nullglob dotglob
    for hook in "$B9R_ROOT/hooks/$phase/"*; do
        if ! "$@" "$hook"; then
            printf 'b9r: %s hook %s failed.\n' "$phase" "${hook##*/}" >&2
            return 1
        fi
    done
)
