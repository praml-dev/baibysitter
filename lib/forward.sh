#!/usr/bin/env bash

source "$(dirname -- "${BASH_SOURCE[0]}")/defaults.sh"
forward_image=$B9R_DEFAULT_FORWARD_IMAGE

# No arguments. Loads the configured engine backend.
forward_backend() {
    workspace_backend
}

# $1: port text. Prints a canonical port number from 1 through 65535.
forward_validate_port() {
    [[ $1 =~ ^[0-9]{1,5}$ ]] || { workspace_error "invalid port: $1"; return; }
    local port=$((10#$1))
    (( port >= 1 && port <= 65535 )) || { workspace_error "port must be between 1 and 65535: $1"; return; }
    printf '%s\n' "$port"
}

# $1: workspace name. Requires an owned, running container attached to the bridge.
forward_target() {
    local details status network_id
    local -a record
    details=$(workspace_container_id "$1" network) || return
    mapfile -t record <<<"$details"
    read -r status network_id <<<"${record[1]-}"
    [[ $status == running ]] || { workspace_error "$1 is not running"; return; }
    [[ $network_id == "$forward_network" ]] || { workspace_error "$1 is not attached to $engine_workspace_network_name"; return; }
}

# $1: host port. Prints Compose-owned relay ID, workspace and target port.
forward_find() {
    engine_forward_find "$1"
}

# $1: host port; $2: workspace name; $3: target port; optional $4 image.
forward_create_relay() {
    engine_forward_create "$1" "$2" "$3" "${4:-$forward_image}"
}

# $1: host port; $2: workspace name; $3: target port.
# Creates an owned TCP relay, idempotently preserving an identical rule.
forward_add() (
    local host_port=$1 workspace=$2 target_port=$3 existing id existing_workspace existing_target_port
    local -a rows
    exec {lock_fd}<"$B9R_ROOT/lib"
    flock -x "$lock_fd" || exit 1
    trap 'flock -u "$lock_fd" || :' EXIT
    forward_backend || exit $?
    forward_network=$(engine_ensure_workspace_network) || exit $?
    forward_target "$workspace" || exit $?
    existing=$(forward_find "$host_port") || exit $?
    if [[ -n $existing ]]; then
        mapfile -t rows <<<"$existing"
        if (( ${#rows[@]} != 1 )); then
            workspace_error "multiple forwarding relays use $host_port/tcp"
            exit 1
        fi
        read -r id existing_workspace existing_target_port <<<"${rows[0]}"
        if [[ $existing_workspace == "$workspace" && $existing_target_port == "$target_port" ]]; then
            forward_create_relay "$host_port" "$workspace" "$target_port" || exit $?
            printf '%s\n' "Already forwarding $host_port/tcp to $workspace:$target_port."
            exit 0
        fi
        workspace_error "$host_port/tcp is already forwarded; remove it first"
        exit 1
    fi
    forward_create_relay "$host_port" "$workspace" "$target_port" || {
        workspace_error "could not start forwarding $host_port/tcp; the host port may be in use"
        exit 1
    }
    printf 'Forwarding 0.0.0.0:%s/tcp to %s:%s.\n' "$host_port" "$workspace" "$target_port"
)

# $1: host port. Removes only an owned Compose relay for that port.
forward_remove() {
    local found id workspace target_port
    local -a rows
    found=$(forward_find "$1") || return
    [[ -n $found ]] || { workspace_error "no forwarding rule for $1/tcp"; return; }
    mapfile -t rows <<<"$found"
    if (( ${#rows[@]} != 1 )); then
        workspace_error "multiple forwarding relays use $1/tcp"
        return 1
    fi
    read -r id workspace target_port <<<"${rows[0]}"
    engine_forward_remove "$id" "$1" || return
    printf 'Removed forwarding 0.0.0.0:%s/tcp.\n' "$1"
}

# No arguments. Lists TCP relays and flags missing workspace names.
forward_list() {
    local rows id status port workspace target_port actual
    rows=$(engine_forward_list) || return
    printf '%-8s %-8s %-18s %-11s %s\n' BIND STATE WORKSPACE TARGET_PORT RELAY
    while read -r id status port workspace target_port; do
        [[ -n $id ]] || continue
        actual=$(workspace_container_id "$workspace" 2>/dev/null) || actual=
        [[ -n $actual ]] || status=orphaned
        printf '0.0.0.0:%-4s %-8s %-18s %-11s %s\n' "$port" "$status" "$workspace" "$target_port" "${id:0:12}"
    done <<<"$rows"
}

# $1: workspace name. Removes Compose relays targeting this DNS name.
# The post-down hook calls this while its parent holds the workspace lock.
forward_remove_workspace() {
    local rows id workspace host_port target_port state
    rows=$(engine_forward_records) || return
    while read -r id workspace host_port target_port state; do
        [[ -n $id && $workspace == "$1" ]] || continue
        engine_forward_remove "$id" "$host_port" || return
    done <<<"$rows"
}
