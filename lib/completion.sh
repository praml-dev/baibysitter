#!/usr/bin/env bash

# No arguments. Prints currently managed workspace names for interactive
# completion, or nothing if the engine does not respond within one second.
b9r_completion_workspaces() {
    local names
    names=$(timeout --kill-after=0.1s 1s b9r list 2>/dev/null) || return 0
    [[ -n $names ]] && printf '%s\n' "$names"
}
