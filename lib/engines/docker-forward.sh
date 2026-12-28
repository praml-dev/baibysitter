#!/usr/bin/env bash
# Docker CLI mapping for the forwarding capability. Callers hold the lifecycle lock.
forward_label=dev.baibysitter.forward
forward_tcp_label=dev.baibysitter.forward.protocol=tcp

# Args: Docker ps options for a query restricted to our TCP relays.
engine_forward_tcp_query() {
    "$engine_command" ps --all --filter "label=$forward_label=true" --filter "label=$forward_tcp_label" "$@"
}

# Host port: relay ID, workspace, target ID, target port.
engine_forward_find() {
    engine_forward_tcp_query --filter "label=dev.baibysitter.forward.port=$1" --format \
        '{{.ID}} {{.Label "dev.baibysitter.forward.workspace"}} {{.Label "dev.baibysitter.forward.target"}} {{.Label "dev.baibysitter.forward.target-port"}}'
}

# TCP relay ID, status, host port, workspace, target port, target ID.
engine_forward_list() {
    engine_forward_tcp_query --format \
        '{{.ID}} {{.State}} {{.Label "dev.baibysitter.forward.port"}} {{.Label "dev.baibysitter.forward.workspace"}} {{.Label "dev.baibysitter.forward.target-port"}} {{.Label "dev.baibysitter.forward.target"}}'
}

# All managed relays: ID, name, workspace, target ID, host port, target port, state, protocol.
engine_forward_records() {
    "$engine_command" ps --all --filter "label=$forward_label=true" --format \
        '{{.ID}} {{.Names}} {{.Label "dev.baibysitter.forward.workspace"}} {{.Label "dev.baibysitter.forward.target"}} {{.Label "dev.baibysitter.forward.port"}} {{.Label "dev.baibysitter.forward.target-port"}} {{.State}} {{.Label "dev.baibysitter.forward.protocol"}}'
}

# All managed relay IDs, workspace names and target IDs.
engine_forward_targets() {
    "$engine_command" ps --all --filter "label=$forward_label=true" --format \
        '{{.ID}} {{.Label "dev.baibysitter.forward.workspace"}} {{.Label "dev.baibysitter.forward.target"}}'
}

# Relay ID: state, ownership, protocol, workspace, target ID, host port, target port.
engine_forward_verify_record() {
    "$engine_command" inspect --type container --format \
        '{{.State.Status}} {{index .Config.Labels "dev.baibysitter.forward"}} {{index .Config.Labels "dev.baibysitter.forward.protocol"}} {{index .Config.Labels "dev.baibysitter.forward.workspace"}} {{index .Config.Labels "dev.baibysitter.forward.target"}} {{index .Config.Labels "dev.baibysitter.forward.port"}} {{index .Config.Labels "dev.baibysitter.forward.target-port"}}' "$1"
}

# Relay ID: image, target ID, state, ownership, protocol, workspace, host port, target port.
engine_forward_replace_record() {
    "$engine_command" inspect --type container --format \
            '{{.Image}} {{index .Config.Labels "dev.baibysitter.forward.target"}} {{.State.Status}} {{index .Config.Labels "dev.baibysitter.forward"}} {{index .Config.Labels "dev.baibysitter.forward.protocol"}} {{index .Config.Labels "dev.baibysitter.forward.workspace"}} {{index .Config.Labels "dev.baibysitter.forward.port"}} {{index .Config.Labels "dev.baibysitter.forward.target-port"}}' "$1"
}

# Host port, workspace, target port, target ID, state, image, workspace network.
engine_forward_create() {
    local host_port=$1 workspace=$2 target_port=$3 target_id=$4 state=$5
    local command=run options=(--detach) image=$6 network=$7
    engine_ensure_egress_network >/dev/null || return
    if [[ $state == stopped ]]; then command=create; options=(); fi
    "$engine_command" "$command" "${options[@]}" --name "b9r-forward-tcp-$host_port" --restart unless-stopped \
        --network name=b9r-internet-bridge,gw-priority=1 --network "$network" --sysctl net.ipv4.ip_forward=0 \
        --label "$forward_label=true" --label "$forward_tcp_label" \
        --label "dev.baibysitter.forward.port=$host_port" \
        --label "dev.baibysitter.forward.workspace=$workspace" \
        --label "dev.baibysitter.forward.target=$target_id" \
        --label "dev.baibysitter.forward.target-port=$target_port" \
        --publish "0.0.0.0:$host_port:$host_port/tcp" \
        "$image" "TCP-LISTEN:$host_port,reuseaddr,fork" "TCP:$workspace:$target_port" >/dev/null
}

# One host port per line for completion.
engine_forward_ports() {
    engine_forward_tcp_query --format '{{.Label "dev.baibysitter.forward.port"}}'
}

# All managed relay names, workspace names and target IDs.
engine_forward_named_targets() {
    "$engine_command" ps --all --filter "label=$forward_label=true" --format \
        '{{.Names}} {{.Label "dev.baibysitter.forward.workspace"}} {{.Label "dev.baibysitter.forward.target"}}'
}
