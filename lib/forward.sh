#!/usr/bin/env bash

forward_label=dev.baibysitter.forward
forward_target_label=dev.baibysitter.forward.target
forward_workspace_label=dev.baibysitter.forward.workspace
forward_network_label=dev.baibysitter.network
source "$(dirname -- "${BASH_SOURCE[0]}")/defaults.sh"
forward_image=$B9R_DEFAULT_FORWARD_IMAGE

# Args: none. Loads the local Docker adapter and ensures the managed bridge exists.
forward_backend() {
    workspace_backend || return
    [[ $B9R_ENGINE == docker ]] || { workspace_error 'port forwarding requires local Docker'; return; }
    source "$workspace_root/lib/engines/docker.sh"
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
    local id status runtime managed network_id format
    id=$(workspace_container_id "$1") || return
    printf -v format '{{.State.Status}} %s {{index .Config.Labels "%s"}} {{with index .NetworkSettings.Networks "%s"}}{{.NetworkID}}{{end}}' \
        "$engine_runtime_format" "$workspace_label" "$engine_workspace_network_name"
    local details
    details=$(docker inspect --type container --format "$format" "$id") || return
    read -r status runtime managed network_id <<<"$details"
    [[ $status == running ]] || { workspace_error "$1 is not running"; return; }
    [[ $managed == true && ( $runtime == sysbox-runc || $runtime == runsc || $runtime == builtin ) ]] || {
        workspace_error "$1 is not a b9r-managed environment"; return;
    }
    [[ $network_id == "$forward_network" ]] || { workspace_error "$1 is not attached to $engine_workspace_network_name"; return; }
    printf '%s\n' "$id"
}

# $1: port; $2: tcp or udp. Finds a managed relay by labels, never by name alone.
# Prints relay ID and labels on separate lines.
forward_find() {
    local format
    printf -v format '{{.ID}} {{.Label "dev.baibysitter.forward.protocol"}} {{.Label "%s"}} {{.Label "%s"}} {{.Label "dev.baibysitter.forward.port"}} {{.Label "dev.baibysitter.forward.target-port"}}' \
        "$forward_workspace_label" "$forward_target_label"
    docker ps --all --filter "label=$forward_label=true" --format "$format" |
        awk -v p="$1" -v proto="$2" '$2 == proto && $5 == p {print $1, $3, $4, $6}'
}

# $1: host port; $2: workspace name; $3: target port; $4: protocol.
# Creates an owned detached relay, idempotently preserving an identical rule.
forward_add() (
    local host_port=$1 workspace=$2 target_port=$3 protocol=$4 target_id existing id name transport listener
    local relay_options=()
    exec {lock_fd}<"$workspace_root/lib/workspace.sh"
    flock -x "$lock_fd" || exit 1
    trap 'flock -u "$lock_fd" || :' EXIT
    forward_backend || exit $?
    forward_network=$(engine_ensure_workspace_network) || exit $?
    target_id=$(forward_target_id "$workspace") || exit $?
    existing=$(forward_find "$host_port" "$protocol") || exit $?
    if [[ -n $existing ]]; then
        read -r id existing_workspace existing_target existing_target_port <<<"$existing"
        if [[ $existing_workspace == "$workspace" && $existing_target == "$target_id" && $existing_target_port == "$target_port" ]]; then
            printf '%s\n' "Already forwarding $host_port/$protocol to $workspace:$target_port."
            exit 0
        fi
        workspace_error "$host_port/$protocol is already forwarded; remove it first"
        exit 1
    fi
    name="b9r-forward-${protocol}-${host_port}"
    transport=TCP
    listener=TCP-LISTEN
    if [[ $protocol == udp ]]; then
        transport=UDP
        listener=UDP-RECVFROM
        relay_options=(-T 60)
    fi
    docker run --detach --name "$name" --restart unless-stopped \
        --network "$forward_network" \
        --label "$forward_label=true" --label "dev.baibysitter.forward.protocol=$protocol" \
        --label "dev.baibysitter.forward.port=$host_port" \
        --label "dev.baibysitter.forward.workspace=$workspace" \
        --label "dev.baibysitter.forward.target=$target_id" \
        --label "dev.baibysitter.forward.target-port=$target_port" \
        --publish "0.0.0.0:$host_port:$host_port/$protocol" \
        "$forward_image" "${relay_options[@]}" "$listener:$host_port,reuseaddr,fork" "$transport:$workspace:$target_port" >/dev/null || {
            workspace_error "could not start forwarding $host_port/$protocol; the host port may be in use"
            exit 1
        }
    printf 'Forwarding 0.0.0.0:%s/%s to %s:%s.\n' "$host_port" "$protocol" "$workspace" "$target_port"
)

# $1: host port; $2: tcp or udp. Removes only an owned relay matching both labels.
forward_remove() {
    local found id workspace target
    found=$(forward_find "$1" "$2") || return
    [[ -n $found ]] || { workspace_error "no forwarding rule for $1/$2"; return; }
    read -r id workspace target <<<"$found"
    docker rm --force "$id" >/dev/null || return
    printf 'Removed forwarding 0.0.0.0:%s/%s.\n' "$1" "$2"
}

# No arguments. Lists relay inventory from Docker and flags relays with stale targets.
forward_list() {
    local rows id protocol workspace target port target_port status actual
    rows=$(docker ps --all --filter "label=$forward_label=true" --format \
        '{{.ID}} {{.State}} {{.Label "dev.baibysitter.forward.protocol"}} {{.Label "dev.baibysitter.forward.port"}} {{.Label "dev.baibysitter.forward.workspace"}} {{.Label "dev.baibysitter.forward.target-port"}} {{.Label "dev.baibysitter.forward.target"}}') || return
    printf '%-8s %-5s %-8s %-18s %-11s %-14s %s\n' BIND PROTO STATE WORKSPACE TARGET_PORT TARGET_ID RELAY
    while read -r id status protocol port workspace target_port target; do
        [[ -n $id ]] || continue
        actual=$(docker inspect --type container --format '{{.Id}}' "$workspace" 2>/dev/null || :)
        if [[ $actual != "$target" ]]; then status=orphaned; fi
        printf '0.0.0.0:%-4s %-5s %-8s %-18s %-11s %-14s %s\n' "$port" "$protocol" "$status" "$workspace" "$target_port" "${target:0:12}" "${id:0:12}"
    done <<<"$rows"
}

# $1: target ID; $2: workspace name. Removes managed relay containers targeting this exact ID.
forward_remove_workspace() {
    local target_id=$1 rows id workspace target
    rows=$(docker ps --all --filter "label=$forward_label=true" --format \
        '{{.ID}} {{.Label "dev.baibysitter.forward.workspace"}} {{.Label "dev.baibysitter.forward.target"}}') || return
    while read -r id workspace target; do
        [[ -n $id && $workspace == "$2" && $target == "$target_id" ]] || continue
        docker rm --force "$id" >/dev/null || return
    done <<<"$rows"
}
