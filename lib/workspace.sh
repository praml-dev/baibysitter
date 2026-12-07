#!/usr/bin/env bash

workspace_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
source "$workspace_root/lib/engines/docker.sh"
source "$workspace_root/lib/runtimes/sysbox.sh"

workspace_label=dev.baibysitter.managed

workspace_error() {
    printf 'b9r: %s\n' "$*" >&2
    return 1
}

workspace_validate_name() {
    [[ $1 =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ ]] ||
        workspace_error "invalid environment name: $1"
}

workspace_container_id() {
    local details id actual_runtime managed
    workspace_validate_name "$1" || return
    details=$(engine_container_metadata "$1" "$workspace_label") ||
        { workspace_error "cannot inspect environment $1"; return; }
    read -r id actual_runtime managed <<<"$details"
    if [[ $actual_runtime != "$(runtime_name)" || $managed != true ]]; then
        workspace_error "$1 is not a b9r-managed Sysbox environment"
        return
    fi
    printf '%s\n' "$id"
}

workspace_create() (
    local name=$1 image id selected_runtime
    workspace_validate_name "$name" || exit 1
    runtime_require_available || exit 1
    selected_runtime=$(runtime_name)

    printf 'Building the Debian 13 Docker-in-Docker image…\n' >&2
    image=$(engine_build_image "$workspace_root/images/debian-13/Dockerfile") || exit 1
    id=$(engine_create_container "$name" "$selected_runtime" "$workspace_label" "$image") || exit 1

    cleanup() {
        engine_container_logs "$id" >&2 || :
        engine_remove_container "$id" || :
    }

    trap cleanup EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    engine_start_container "$id" || exit 1
    # This command probes the daemon inside the Debian workspace.
    engine_wait_for_command 60 "$id" docker info ||
        { workspace_error 'the inner Docker daemon did not become ready'; exit 1; }
    trap - EXIT
    printf '%s\n' "$name"
)

workspace_list() {
    engine_list_containers "$workspace_label"
}

workspace_run() {
    local name=$1 user=$2 tty=$3 id
    shift 3
    id=$(workspace_container_id "$name") || return
    engine_run_command "$id" "$user" "$tty" "$@"
}

workspace_remove() {
    local name=$1 id
    id=$(workspace_container_id "$name") || return
    engine_remove_container "$id" || return
    printf '%s\n' "$name"
}
