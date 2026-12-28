#!/usr/bin/env bash

source "$(dirname -- "${BASH_SOURCE[0]}")/defaults.sh"
forward_image=$B9R_DEFAULT_FORWARD_IMAGE

# No arguments. Loads the backend and requires its Docker adapter.
forward_backend() {
    workspace_backend || return
    [[ $B9R_ENGINE == docker ]] || { workspace_error 'port forwarding requires local Docker'; return; }
}

# $1: port text. Prints a canonical port number from 1 through 65535.
forward_validate_port() {
    [[ $1 =~ ^[0-9]{1,5}$ ]] || { workspace_error "invalid port: $1"; return; }
    local port=$((10#$1))
    (( port >= 1 && port <= 65535 )) || { workspace_error "port must be between 1 and 65535: $1"; return; }
    printf '%s\n' "$port"
}

# $1: workspace name. Requires an owned, running container attached to the bridge.
# Prints its full Docker ID.
forward_target_id() {
    local details status network_id
    local -a record
    details=$(workspace_container_id "$1" network) || return
    mapfile -t record <<<"$details"
    read -r status network_id <<<"${record[1]-}"
    [[ $status == running ]] || { workspace_error "$1 is not running"; return; }
    [[ $network_id == "$forward_network" ]] || { workspace_error "$1 is not attached to $engine_workspace_network_name"; return; }
    printf '%s\n' "${record[0]}"
}

# $1: host port. Finds owned TCP relays by labels; prints IDs and target labels.
forward_find() {
    engine_forward_find "$1"
}

# $1: relay ID; $2: host port; $3: desired running/stopped state.
# Rename first so the durable container name records the intended state even if
# the process is interrupted before the old relay releases its published port.
forward_stage_relay() {
    local id=$1 host_port=$2 desired_state=$3 name stage status
    name=$(engine_container_name "$id") || return
    name=${name#/}
    if [[ $name =~ ^b9r-forward-staged-tcp-${host_port}-(running|stopped)-[0-9a-f]{12}$ ]]; then
        stage=$name
    else
        [[ $name == "b9r-forward-tcp-$host_port" ]] || {
            workspace_error "refusing to stage unexpected relay name $name"; return 1;
        }
        stage="b9r-forward-staged-tcp-${host_port}-${desired_state}-${id:0:12}"
        engine_rename_container "$id" "$stage" || return
    fi
    status=$(engine_container_state "$stage") || return
    case $status in
        running) engine_stop_container "$stage" || return ;;
        exited|created) ;;
        *) workspace_error "cannot safely stage forwarding relay $id in state $status"; return 1 ;;
    esac
    printf '%s\n' "$stage"
}

# $1: Docker ID; $2: workspace name; $3: target ID; $4: host port;
# $5: target port; $6: desired running/stopped state.
forward_verify_relay() {
    local id=$1 workspace=$2 target=$3 host_port=$4 target_port=$5 desired=$6 details
    details=$(engine_forward_verify_record "$id") || return
    local actual_state managed protocol actual_workspace actual_target actual_host actual_port
    read -r actual_state managed protocol actual_workspace actual_target actual_host actual_port <<<"$details"
    [[ $managed == true && $protocol == tcp &&
        $actual_workspace == "$workspace" && $actual_target == "$target" &&
        $actual_host == "$host_port" && $actual_port == "$target_port" &&
        ( ( $desired == running && $actual_state == running ) ||
            ( $desired == stopped && ( $actual_state == exited || $actual_state == created ) ) ) ]] || {
        workspace_error "forwarding relay $id does not match its rule (state $actual_state, requested $desired; workspace $actual_workspace, target ${actual_target:0:12})"; return 1;
    }
}

# $1: host port; $2: workspace name; $3: target port; $4: target ID;
# $5: running or stopped; $6: image ID when updating. Caller holds the workspace lock.
forward_create_relay() {
    local host_port=$1 workspace=$2 target_port=$3 target_id=$4 state=$5
    engine_forward_create "$host_port" "$workspace" "$target_port" "$target_id" "$state" "${6:-$forward_image}" "$forward_network"
}

# $1: container ID. Returns 0 if that exact ID exists, 1 if absent, 2 on query failure.
forward_target_exists() {
    engine_container_exists "$1"
}

# $1: host port; $2: workspace name; $3: target port.
# Creates an owned TCP relay, idempotently preserving an identical rule.
forward_add() (
    local host_port=$1 workspace=$2 target_port=$3 target_id existing id
    exec {lock_fd}<"$workspace_root/lib"
    flock -x "$lock_fd" || exit 1
    trap 'flock -u "$lock_fd" || :' EXIT
    forward_backend || exit $?
    forward_network=$(engine_ensure_workspace_network) || exit $?
    target_id=$(forward_target_id "$workspace") || exit $?
    existing=$(forward_find "$host_port") || exit $?
    if [[ -n $existing ]]; then
        read -r id existing_workspace existing_target existing_target_port <<<"$existing"
        if [[ $existing_workspace == "$workspace" && $existing_target == "$target_id" && $existing_target_port == "$target_port" ]]; then
            printf '%s\n' "Already forwarding $host_port/tcp to $workspace:$target_port."
            exit 0
        fi
        workspace_error "$host_port/tcp is already forwarded; remove it first"
        exit 1
    fi
    forward_create_relay "$host_port" "$workspace" "$target_port" "$target_id" running || {
            workspace_error "could not start forwarding $host_port/tcp; the host port may be in use"
            exit 1
        }
    printf 'Forwarding 0.0.0.0:%s/tcp to %s:%s.\n' "$host_port" "$workspace" "$target_port"
)

# $1: host port. Removes only an owned TCP relay for that port.
forward_remove() {
    local found id workspace target
    found=$(forward_find "$1") || return
    [[ -n $found ]] || { workspace_error "no forwarding rule for $1/tcp"; return; }
    read -r id workspace target <<<"$found"
    engine_remove_container "$id" || return
    printf 'Removed forwarding 0.0.0.0:%s/tcp.\n' "$1"
}

# No arguments. Lists TCP relays and flags stale targets.
forward_list() {
    local rows id workspace target port target_port status actual
    rows=$(engine_forward_list) || return
    printf '%-8s %-8s %-18s %-11s %-14s %s\n' BIND STATE WORKSPACE TARGET_PORT TARGET_ID RELAY
    while read -r id status port workspace target_port target; do
        [[ -n $id ]] || continue
        actual=$(engine_container_id "$workspace" 2>/dev/null || :)
        if [[ $actual != "$target" ]]; then status=orphaned; fi
        printf '0.0.0.0:%-4s %-8s %-18s %-11s %-14s %s\n' "$port" "$status" "$workspace" "$target_port" "${target:0:12}" "${id:0:12}"
    done <<<"$rows"
}

# $1: relay ID; $2: workspace name; $3: target ID; $4: host port;
# $5: target port; $6: desired image ID for an explicit update (or empty); $7: desired state.
# Retains a staged container as durable recovery data until replacement verifies.
forward_reconcile_relay() {
    local relay_id=$1 workspace=$2 target_id=$3 host_port=$4 target_port=$5 image_id=$6 desired=$7
    local canonical="b9r-forward-tcp-$host_port" rows id name rule_workspace rule_target rule_port rule_target_port state protocol extra
    local stage_id= stage_name= stage_state= canonical_id= current_image details status actual_target
    rows=$(engine_forward_records) || return
    while read -r id name rule_workspace rule_target rule_port rule_target_port state protocol extra; do
        [[ -n $id && $rule_workspace == "$workspace" && $rule_port == "$host_port" &&
            $rule_target_port == "$target_port" && $protocol == tcp && -z ${extra-} ]] || continue
        if [[ $name =~ ^b9r-forward-staged-tcp-${host_port}-(running|stopped)-[0-9a-f]{12}$ ]]; then
            if [[ -n $stage_id ]]; then
                workspace_error "multiple staged relays exist for forwarding $host_port/tcp"; return 1
            fi
            stage_id=$id; stage_name=$name; stage_state=${BASH_REMATCH[1]}
        elif [[ $name == "$canonical" ]]; then
            if [[ -n $canonical_id ]]; then
                workspace_error "multiple canonical relays exist for forwarding $host_port/tcp"; return 1
            fi
            canonical_id=$id
        else
            workspace_error "unexpected managed relay name $name for forwarding $host_port/tcp"; return 1
        fi
    done <<<"$rows"
    if [[ -n $stage_id ]]; then desired=$stage_state; fi

    if [[ -n $canonical_id ]]; then
        details=$(engine_forward_replace_record "$canonical_id") || return
        read -r current_image actual_target status managed protocol rule_workspace rule_port rule_target_port <<<"$details"
        if [[ $managed != true || $protocol != tcp || $rule_workspace != "$workspace" ||
            $rule_port != "$host_port" || $rule_target_port != "$target_port" ]]; then
            workspace_error "refusing to replace unverified relay $canonical"; return 1
        fi
        if [[ $actual_target == "$target_id" && ( -z $image_id || $current_image == "$image_id" ) ]]; then
            if [[ $desired == running && $status != running ]]; then
                engine_start_container "$canonical_id" || return
            elif [[ $desired == stopped && $status == running ]]; then
                engine_stop_container "$canonical_id" || return
            fi
            status=$(engine_container_state "$canonical_id") || return
            if [[ ( $desired == running && $status == running ) ||
                ( $desired == stopped && ( $status == exited || $status == created ) ) ]]; then
                [[ -z $stage_id ]] || engine_remove_container "$stage_id" || return
                return 0
            fi
            workspace_error "forwarding relay $canonical is not in the requested $desired state"; return 1
        fi
        if [[ -z $stage_id ]]; then
            stage_name=$(forward_stage_relay "$canonical_id" "$host_port" "$desired") || return
            stage_id=$(engine_find_container_name "$stage_name") || return
        else
            # The staged record is authoritative; discard only our exact managed partial replacement.
            engine_remove_container "$canonical_id" || return
        fi
        [[ -n $stage_id ]] || { workspace_error "could not retain forwarding rule for $host_port/tcp"; return 1; }
    elif [[ -z $stage_id ]]; then
        workspace_error "forwarding rule $host_port/tcp disappeared before it could be replaced"; return 1
    fi

    status=$(engine_container_state "$stage_id") || return
    if [[ $status == running ]]; then engine_stop_container "$stage_id" || return
    elif [[ $status != exited && $status != created ]]; then
        workspace_error "cannot safely replace staged relay $stage_id in state $status"; return 1
    fi
    forward_create_relay "$host_port" "$workspace" "$target_port" "$target_id" "$desired" "$image_id" || return
    canonical_id=$(engine_find_container_name "$canonical") || return
    [[ -n $canonical_id ]] || { workspace_error "replacement relay $canonical was not created"; return 1; }
    forward_verify_relay "$canonical_id" "$workspace" "$target_id" "$host_port" "$target_port" "$desired" || return
    engine_remove_container "$stage_id"
}

# $1: target ID; $2: workspace name. Prints validated host port, target port,
# and state for each relay to restore after a workspace replacement.
forward_snapshot_workspace() {
    local rows relay name target host port state protocol container_name extra
    rows=$(engine_forward_records) || return
    while read -r relay container_name name target host port state protocol extra; do
        [[ -n $relay && $name == "$2" ]] || continue
        if [[ -n $1 && $target != "$1" ]]; then continue; fi
        if [[ -z $1 ]]; then
            if forward_target_exists "$target"; then continue; else
                [[ $? == 1 ]] || { workspace_error "cannot verify target of forwarding relay $relay"; return 1; }
            fi
        fi
        if [[ $protocol != tcp || -n $extra ]] ||
            ! forward_validate_port "$host" >/dev/null || ! forward_validate_port "$port" >/dev/null; then
            workspace_error "cannot safely restore forwarding relay $relay"; return 1
        fi
        if [[ $container_name == "b9r-forward-tcp-$host" ]]; then
            case $state in
                running) state=running ;;
                exited|created) state=stopped ;;
                *) workspace_error "cannot safely restore forwarding relay $relay in state $state"; return 1 ;;
            esac
        elif [[ $container_name =~ ^b9r-forward-staged-tcp-${host}-(running|stopped)-[0-9a-f]{12}$ ]]; then
            state=${BASH_REMATCH[1]}
        else
            workspace_error "cannot safely restore forwarding relay $relay"; return 1
        fi
        printf '%s %s %s\n' "$host" "$port" "$state"
    done <<<"$rows"
}

# $1: target ID; $2: workspace name. Removes managed relay containers targeting this exact ID.
forward_remove_workspace() {
    local target_id=$1 rows id workspace target
    rows=$(engine_forward_targets) || return
    while read -r id workspace target; do
        [[ -n $id && $workspace == "$2" && $target == "$target_id" ]] || continue
        engine_remove_container "$id" || return
    done <<<"$rows"
}
