#!/usr/bin/env bash
# Docker Compose mapping for workspace TCP forwarding.
forward_label=dev.baibysitter.forward
forward_tcp_label=dev.baibysitter.forward.protocol=tcp
engine_forward_compose_file=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)/proxies/forward/compose.yaml

# Args: Docker ps options for Compose-owned TCP relays.
engine_forward_tcp_query() {
    "$engine_command" ps --all \
        --filter "label=$forward_label=true" \
        --filter "label=$forward_tcp_label" \
        --filter label=com.docker.compose.project \
        --filter label=com.docker.compose.service=relay "$@"
}

# Host port: relay ID, workspace name, target port.
engine_forward_find() {
    engine_forward_tcp_query --filter "label=dev.baibysitter.forward.port=$1" --format \
        '{{.ID}} {{.Label "dev.baibysitter.forward.workspace"}} {{.Label "dev.baibysitter.forward.target-port"}}'
}

# TCP relay ID, status, host port, workspace and target port.
engine_forward_list() {
    engine_forward_tcp_query --format \
        '{{.ID}} {{.State}} {{.Label "dev.baibysitter.forward.port"}} {{.Label "dev.baibysitter.forward.workspace"}} {{.Label "dev.baibysitter.forward.target-port"}}'
}

# All Compose-owned relays: ID, workspace, host port, target port and state.
engine_forward_records() {
    engine_forward_tcp_query --format \
        '{{.ID}} {{.Label "dev.baibysitter.forward.workspace"}} {{.Label "dev.baibysitter.forward.port"}} {{.Label "dev.baibysitter.forward.target-port"}} {{.State}}'
}

# One TCP host port per line for completion.
engine_forward_ports() {
    engine_forward_tcp_query --format '{{.Label "dev.baibysitter.forward.port"}}'
}

# Host port, workspace name, target port, image. Compose project is unique per host port.
engine_forward_create() {
    local host_port=$1 workspace=$2 target_port=$3 image=$4
    local project="b9r-forward-tcp-$host_port"
    engine_ensure_workspace_network >/dev/null || return
    engine_ensure_egress_network >/dev/null || return
    B9R_FORWARD_IMAGE=$image B9R_FORWARD_HOST_PORT=$host_port \
        B9R_FORWARD_WORKSPACE=$workspace B9R_FORWARD_TARGET_PORT=$target_port \
        engine_compose_config '' "$engine_forward_compose_file" "$project" || return
    B9R_FORWARD_IMAGE=$image B9R_FORWARD_HOST_PORT=$host_port \
        B9R_FORWARD_WORKSPACE=$workspace B9R_FORWARD_TARGET_PORT=$target_port \
        engine_compose_up '' "$engine_forward_compose_file" "$project" relay 20 >/dev/null
}

# Relay ID and host port. Verify service ownership before removing its Compose service.
engine_forward_remove() {
    local id=$1 host_port=$2 details image owner protocol workspace actual_port target_port project service
    local expected_project="b9r-forward-tcp-$host_port"
    details=$("$engine_command" inspect --type container --format \
        '{{.Config.Image}} {{index .Config.Labels "dev.baibysitter.forward"}} {{index .Config.Labels "dev.baibysitter.forward.protocol"}} {{index .Config.Labels "dev.baibysitter.forward.workspace"}} {{index .Config.Labels "dev.baibysitter.forward.port"}} {{index .Config.Labels "dev.baibysitter.forward.target-port"}} {{index .Config.Labels "com.docker.compose.project"}} {{index .Config.Labels "com.docker.compose.service"}}' \
        "$id") || return
    read -r image owner protocol workspace actual_port target_port project service <<<"$details"
    if [[ $owner != true || $protocol != tcp || $actual_port != "$host_port" ||
        $project != "$expected_project" || $service != relay ]]; then
        printf 'b9r: refusing to remove a container not owned by forwarding port %s/tcp.\n' "$host_port" >&2
        return 1
    fi
    B9R_FORWARD_IMAGE=$image B9R_FORWARD_HOST_PORT=$host_port \
        B9R_FORWARD_WORKSPACE=$workspace B9R_FORWARD_TARGET_PORT=$target_port \
        engine_compose_project '' "$engine_forward_compose_file" "$project" 30s \
            rm --force --stop relay >/dev/null
}
