#!/usr/bin/env bash

workspace_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
source "$workspace_root/lib/config.sh"

workspace_backend() {
    b9r_load_config "$workspace_root/config.sh" || return
    workspace_load_adapters
}

workspace_load_adapters() {
    b9r_validate_backend "$B9R_ENGINE" "$B9R_RUNTIME" || return
    if ! command -v "$B9R_ENGINE" >/dev/null; then
        workspace_error "$B9R_ENGINE is not installed. Run b9r setup to install it."
        return
    fi
    source "$workspace_root/lib/engines/$B9R_ENGINE.sh"
    source "$workspace_root/lib/runtimes/$B9R_RUNTIME.sh"
}

workspace_label=dev.baibysitter.managed

workspace_error() {
    printf 'b9r: %s\n' "$*" >&2
    return 1
}

workspace_validate_name() {
    [[ $1 =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ ]] ||
        workspace_error "invalid environment name: $1"
}

workspace_container() {
    local name=$1 worker=$2 details id actual_runtime managed profile lookup=engine_container_metadata
    workspace_validate_name "$name" || return
    if [[ $worker == true ]]; then
        workspace_require_worker_backend || return
        lookup=engine_worker_metadata
    fi
    details=$("$lookup" "$name" "$workspace_label") ||
        { workspace_error "cannot inspect environment $name"; return; }
    read -r id actual_runtime managed profile <<<"$details"
    if [[ $managed != true || ( $actual_runtime != sysbox-runc && $actual_runtime != runsc && $actual_runtime != builtin ) ]]; then
        workspace_error "$name is not a b9r-managed environment"
        return
    fi
    if [[ $worker == true && ( $profile != offline-worker || $actual_runtime != runsc ) ]]; then
        workspace_error "$name is not an offline worker on Docker + gVisor"
        return
    fi
    if [[ $worker != true && $profile == offline-worker ]]; then
        workspace_error 'use --worker for offline worker operations'
        return
    fi
    printf '%s\n' "$id"
}

workspace_build_image() {
    local image_dir=debian-13
    if [[ $B9R_RUNTIME == builtin ]]; then image_dir=debian-13-builtin; fi
    printf 'Building the %s workspace image…\n' "$image_dir" >&2
    engine_build_image "$workspace_root/images/$image_dir/Dockerfile"
}

workspace_create() (
    local name=$1 probe=${2-} image id selected_runtime
    local readiness=(docker info)
    workspace_validate_name "$name" || exit 1
    workspace_backend || exit $?
    runtime_require_available || exit 1
    selected_runtime=$(runtime_name)

    if [[ $B9R_RUNTIME == builtin ]]; then readiness=(true); fi
    image=$(workspace_build_image) || exit 1
    id=$(engine_create_container "$name" "$selected_runtime" "$workspace_label" "$image") || exit 1

    cleanup() {
        engine_container_logs "$id" >&2 || :
        engine_remove_container "$id" || :
    }

    trap cleanup EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    engine_start_container "$id" || exit 1
    engine_wait_for_command 60 "$id" "${readiness[@]}" ||
        { workspace_error 'the workspace did not become ready'; exit 1; }
    if [[ $probe == probe ]]; then
        engine_remove_container "$id" || exit 1
    fi
    trap - EXIT
    printf '%s\n' "$name"
)

workspace_validate_worker_stage() {
    local stage=$1 canonical owner invalid parent metadata uid mode mounts escaped
    if [[ $stage != /* || $stage == *,* || $stage == *\"* || $stage == *\\* || $stage == *[[:cntrl:]]* ]]; then
        workspace_error 'worker stage must be a canonical absolute path without commas, quotes, backslashes or control characters'
        return
    fi
    canonical=$(realpath -e -- "$stage") || return
    owner=$(stat -c '%u:%a' -- "$canonical") || return
    if [[ $canonical != "$stage" || $owner != "$EUID:700" || ! -d $stage/input || ! -d $stage/skills ]]; then
        workspace_error 'worker stage must be a private directory (mode 0700) owned by the caller, with input/ and skills/'
        return
    fi
    parent=${stage%/*}
    while :; do
        parent=${parent:-/}
        metadata=$(stat -c '%u %a' -- "$parent") || return
        read -r uid mode <<<"$metadata"
        if [[ $uid != 0 && $uid != "$EUID" ]] || (( (8#$mode & 022) && !(8#$mode & 01000) )); then
            workspace_error 'worker stage is beneath an untrusted or replaceable directory'
            return
        fi
        [[ $parent == / ]] && break
        parent=${parent%/*}
    done
    escaped=${stage// /\\040}
    mounts=$(B9R_STAGE="$escaped" awk '$5 == ENVIRON["B9R_STAGE"] || index($5, ENVIRON["B9R_STAGE"] "/") == 1 {print; exit}' /proc/self/mountinfo) || return
    if [[ -n $mounts ]]; then
        workspace_error 'worker staging trees cannot contain mountpoints'
        return
    fi
    # Only ordinary file trees prepared by the coordinator. Docker also disables recursive binds.
    invalid=$(find -P "$stage/input" "$stage/skills" -xdev \( -name .git -o ! -uid "$EUID" -o \
        -perm /022 -o \( ! -type d ! -type f \) -o \( -type f -links +1 \) \) -print -quit) || return
    if [[ -n $invalid ]]; then
        workspace_error 'worker input/ and skills/ must contain only caller-owned directories and regular, non-shared files, without .git'
        return
    fi
}

workspace_cleanup_worker() {
    local attempt=$1 ids id failed=0
    ids=$(engine_worker_instances "$attempt") || return
    if [[ -n $ids ]]; then
        while IFS= read -r id; do
            if [[ ! $id =~ ^[0-9a-f]{64}$ ]] || ! engine_worker_remove "$id"; then failed=1; fi
        done <<<"$ids"
    fi
    ids=$(engine_worker_instances "$attempt") || return
    [[ $failed == 0 && -z $ids ]]
}

workspace_require_worker_backend() {
    if [[ $B9R_ENGINE != docker || $B9R_RUNTIME != gvisor ]]; then
        workspace_error 'offline workers require B9R_ENGINE=docker and B9R_RUNTIME=gvisor'
        return
    fi
}

workspace_abort_worker() {
    local attempt=$1 created=$2
    if ! workspace_cleanup_worker "$attempt" || [[ $created == false ]]; then
        workspace_error "worker creation or cleanup may be incomplete; check Docker label dev.baibysitter.attempt=$attempt before retrying" || :
    fi
}

# Called last by the create module. The traps live in the CLI process so a
# supervisor can interrupt it by signaling the CLI PID, not only its group.
workspace_create_worker() {
    local name=$1 image=$2 stage=$3 attempt id gid
    workspace_validate_name "$name" || exit 1
    if [[ $EUID == 0 || ! $image =~ ^sha256:[0-9a-f]{64}$ ]]; then
        workspace_error 'offline workers require a non-root host caller and a full sha256 image ID'
        exit 1
    fi
    workspace_backend || exit $?
    workspace_require_worker_backend || exit 1
    workspace_validate_worker_stage "$stage" || exit 1
    engine_worker_check_host && engine_worker_check_image "$image" || exit 1
    gid=$(id -g) || exit 1
    read -r attempt </proc/sys/kernel/random/uuid || exit 1
    [[ $attempt =~ ^[a-f0-9-]{36}$ ]] || exit 1
    # EXIT runs after function-local variables have gone out of scope.
    workspace_active_attempt=$attempt
    workspace_create_acknowledged=false
    trap 'workspace_abort_worker "$workspace_active_attempt" "$workspace_create_acknowledged"' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    printf 'b9r: creating offline worker %s (dev.baibysitter.attempt=%s)\n' "$name" "$attempt" >&2
    id=$(engine_worker_create "$name" "$image" "$stage" "$EUID" "$gid" "$attempt") || exit 1
    [[ $id =~ ^[0-9a-f]{64}$ ]] || exit 1
    workspace_create_acknowledged=true
    engine_worker_start "$id" "$EUID" "$gid" "$stage" || { workspace_error "offline worker $name did not become ready"; exit 1; }
    trap - EXIT INT TERM
    printf '%s\n' "$name"
}

workspace_list() {
    workspace_backend || return
    engine_list_containers "$workspace_label"
}

workspace_run() {
    local name=$1 user=$2 tty=$3 worker=$4 id
    shift 4
    workspace_backend || return
    if [[ $worker == true && ( -n $user || $tty != false ) ]]; then
        workspace_error 'offline workers do not allow user overrides or TTYs'
        return
    fi
    id=$(workspace_container "$name" "$worker") || return
    if [[ $worker == true ]]; then
        engine_worker_run "$id" "$@"
    else
        engine_run_command "$id" "$user" "$tty" "$@"
    fi
}

workspace_remove() {
    local name=$1 worker=$2 id
    workspace_backend || return
    id=$(workspace_container "$name" "$worker") || return
    if [[ $worker == true ]]; then
        engine_worker_remove "$id" || return
    else
        engine_remove_container "$id" || return
    fi
    printf '%s\n' "$name"
}
