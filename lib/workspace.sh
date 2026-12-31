#!/usr/bin/env bash

source "$B9R_ROOT/lib/config.sh"
source "$B9R_ROOT/lib/images.sh"
source "$B9R_ROOT/lib/hooks.sh"

# No arguments. Loads the checkout's config and sources the selected adapters.
workspace_backend() {
    b9r_load_config "$B9R_ROOT/config.sh" || return
    workspace_load_adapters
}

# No arguments. Sources the selected adapters from $B9R_ROOT into the caller's shell.
workspace_load_adapters() {
    if ! command -v "$B9R_ENGINE" >/dev/null; then
        workspace_error "$B9R_ENGINE is not installed. Run b9r setup to install it."
        return
    fi
    source "$B9R_ROOT/lib/engines/$B9R_ENGINE.sh"
    source "$B9R_ROOT/lib/runtime.sh"
    runtime_select "$B9R_RUNTIME"
}

# Workspace, forwarding and proxy lifecycle operations lock the lib directory.
# Git replaces tracked files during updates, but not this required directory.
workspace_label=dev.baibysitter.managed

# Args: message words. Prints them to stderr and returns 1.
workspace_error() {
    printf 'b9r: %s\n' "$*" >&2
    return 1
}

# $1: workspace name. Returns 0 for a valid hostname label, or reports it and returns 1.
workspace_validate_name() {
    [[ $1 =~ ^[a-zA-Z0-9][a-zA-Z0-9-]{0,61}[a-zA-Z0-9]$ ]] ||
        workspace_error "invalid workspace hostname: $1 (use 2-63 letters or digits, with hyphens only inside)"
}

# $1: explicit or selected workspace name. Diagnose missing selection before engine access.
workspace_require_name() {
    if [[ -z $1 ]]; then
        printf 'b9r: no active workspace; select one with b9r use or specify a workspace name.\n' >&2
        return 2
    fi
    workspace_validate_name "$1"
}

# Name and optional named metadata field. Prints a verified container ID
# followed by any extra fields from the same inspection, starting on a new line.
workspace_container_id() {
    local details id actual_runtime managed
    workspace_validate_name "$1" || return
    details=$(engine_container_metadata "$1" "$workspace_label" "${2-}") ||
        { workspace_error "cannot inspect environment $1"; return; }
    read -r id actual_runtime managed <<<"$details"
    if [[ ! $id =~ ^[0-9a-f]{64}$ ]]; then
        workspace_error "cannot inspect environment $1"; return
    fi
    if [[ $managed != true || ( $actual_runtime != sysbox-runc && $actual_runtime != runsc && $actual_runtime != runc ) ]]; then
        workspace_error "$1 is not a b9r-managed environment"; return
    fi
    printf '%s\n' "$id"
    if [[ $details == *$'\n'* ]]; then printf '%s\n' "${details#*$'\n'}"; fi
}

# $1: validated canonical image ID. Builds its recipe and prints the image reference.
workspace_build_image() {
    local recipe="$B9R_ROOT/images/$1/Dockerfile" refresh_epoch
    # Rebuild and diagnostics can build without holding a workspace lock.
    if [[ -v lock_fd ]]; then
        B9R_WORKSPACE_RECIPE="$recipe" b9r_run_hooks workspace/pre-build {lock_fd}<&- >&2 || return
    else
        B9R_WORKSPACE_RECIPE="$recipe" b9r_run_hooks workspace/pre-build >&2 || return
    fi
    printf 'Building the %s workspace image…\n' "$1" >&2
    # Recipes opt in to a daily refresh; an explicit rebuild overrides it
    # once for the whole batch. Earlier layers remain reusable.
    if grep -Fxq 'ARG B9R_UPDATE_EPOCH' "$recipe"; then
        refresh_epoch=${workspace_refresh_epoch-}
        if [[ -z $refresh_epoch ]]; then refresh_epoch=$(date -u +%F) || return; fi
        B9R_CREATE_ARGS="${B9R_CREATE_ARGS-} --build-arg B9R_UPDATE_EPOCH=$refresh_epoch" engine_build_image "$recipe"
    else
        engine_build_image "$recipe"
    fi
}

# $1: login. Accepts a Debian-style account name, never root.
workspace_valid_login() {
    [[ $1 != root && $1 =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]
}

# No arguments. Prints the operator's login, UID and primary GID.
# Uses the original operator for sudo; direct root gets an unprivileged fallback.
workspace_shell_identity() {
    local host_uid=$EUID entry login password uid gid rest
    if (( EUID == 0 )); then
        if [[ ${SUDO_UID-} =~ ^[1-9][0-9]{0,9}$ ]]; then
            host_uid=$SUDO_UID
        else
            printf 'b9r 1000 1000\n'
            return
        fi
    fi
    entry=$(getent passwd "$host_uid") || {
        workspace_error "cannot look up the workspace operator UID $host_uid"
        return
    }
    IFS=: read -r login password uid gid rest <<<"$entry"
    if ! workspace_valid_login "$login" ||
        [[ $uid != "$host_uid" || ! $gid =~ ^[1-9][0-9]{0,9}$ ]]; then
        workspace_error 'operator login, UID or primary GID is not suitable for a workspace account'
        return
    fi
    printf '%s %s %s\n' "$login" "$uid" "$gid"
}

# $1: new workspace ID. Report separately from workspace liveness. Returns 0
# when ready, 2 after a best-effort daemon failure and confirmed guest cleanup,
# or 1 for required DinD failure or any failure to obtain a valid guest result.
workspace_check_dind() {
    local state
    if ! state=$(engine_workspace_dind_status "$1"); then
        workspace_error 'could not verify the guest Docker startup result'
        return
    fi
    case "$state" in
        ready)
            printf 'b9r: Docker-in-Docker is ready.\n' >&2 ;;
        unavailable)
            if runtime_dind_required; then
                workspace_error 'Docker unavailable: this runtime requires Docker-in-Docker'
                return
            fi
            printf 'b9r: Docker unavailable in this workspace (best-effort Docker-in-Docker).\n' >&2
            return 2 ;;
        *)
            workspace_error 'unexpected guest Docker startup result'
            return ;;
    esac
}

# $1: phase, $2: name, $3: ID (empty before creation), $4: operation.
# The parent retains the workspace lock; hook subprocesses never inherit it.
workspace_run_hooks() {
    B9R_WORKSPACE_NAME="$2" B9R_WORKSPACE_ID="$3" B9R_WORKSPACE_MODE="$4" \
        b9r_run_hooks "workspace/$1" {lock_fd}<&- >&2
}

# $1: workspace name; $2: validated canonical image ID. Optional $3: probe
# (remove after readiness) or rebuild ($4: confirmed old ID; $5: prebuilt image).
# Caller has already loaded and validated the backend configuration.
# Prints the name on success; start, readiness, or account failures clean up
# the new container.
workspace_create() (
    local name=$1 image_id=$2 mode=${3-create} replace_id= image
    local id selected_runtime identity login uid gid shell_user= catalog_id=
    if [[ $mode == rebuild ]]; then
        replace_id=$4
        image=$5
    fi
    local dind_status=0 lock_fd
    workspace_validate_name "$name" || exit 1
    identity=$(workspace_shell_identity) || exit 1
    read -r login uid gid <<<"$identity"
    exec {lock_fd}<"$B9R_ROOT/lib"
    flock -x "$lock_fd" || exit 1
    trap 'flock -u "$lock_fd" || :' EXIT
    workspace_load_adapters || exit $?
    runtime_require_available || exit 1
    selected_runtime=$(runtime_name)

    engine_ensure_workspace_network >/dev/null || exit 1
    workspace_run_hooks pre-up "$name" "" "$mode" || exit 1
    if [[ $mode != rebuild ]]; then
        image=$(workspace_build_image "$image_id") || exit 1
    fi
    if [[ -n $replace_id && $(workspace_container_id "$name") != "$replace_id" ]]; then
        workspace_error "workspace $name changed since confirmation; leaving it alone"
        exit 1
    fi
    if [[ -n $replace_id ]]; then
        workspace_delete_container "$replace_id" "$name" rebuild || exit 1
    fi
    # A probe may run while an explicit service setup inventories the bridge.
    # Never advertise a provisioned account or recipe on a temporary container.
    if [[ $mode != probe ]]; then
        shell_user=$login:$uid:$gid
        catalog_id=$image_id
    fi
    id=$(engine_compose_workspace "$B9R_ROOT/images/workspace-compose.yaml" "$name" "$selected_runtime" \
        "$image" "$shell_user" "$catalog_id") || exit 1

    # No arguments. On unsuccessful setup, logs and removes the container in $id;
    # cleanup failures do not replace the original exit status.
    cleanup() {
        engine_container_logs "$id" >&2 || :
        engine_remove_container "$id" || :
        flock -u "$lock_fd" || :
    }

    trap cleanup EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    engine_wait_for_command 60 "$id" /bin/true ||
        { workspace_error 'the workspace did not become ready'; exit 1; }
    if [[ $mode == probe ]]; then printf 'b9r: Workspace command check passed.\n' >&2; fi
    engine_provision_workspace_user "$id" "$login" "$uid" "$gid" ||
        { workspace_error "could not provision workspace account $login"; exit 1; }
    workspace_check_dind "$id" || dind_status=$?
    (( dind_status == 0 || dind_status == 2 )) || exit 1
    if [[ $mode == probe ]]; then
        engine_remove_container "$id" || exit 1
    fi
    # The workspace is complete. A failed post-up hook leaves it in place.
    trap - EXIT
    if [[ $mode != probe ]]; then
        workspace_run_hooks post-up "$name" "$id" "$mode" || {
            workspace_error "workspace $name was created, but a post-up hook failed"
            exit 1
        }
    fi
    flock -u "$lock_fd" || exit 1
    printf '%s\n' "$name"
)

# No arguments. Prints one managed workspace name per line, including stopped ones.
workspace_list() {
    workspace_backend || return
    engine_list_containers "$workspace_label"
}

# $1: workspace name; $2: user (empty for default); $3: TTY flag (true/false);
# $4 onward: command and arguments. Checks ownership, then replaces the shell
# with the engine client, which forwards the command status on normal execution.
workspace_run() {
    local name=$1 user=$2 tty=$3 id
    shift 3
    workspace_backend || return
    id=$(workspace_container_id "$name") || return
    engine_run_command "$id" "$user" "$tty" "$@"
}

# $1: workspace name; $2: explicit user or an empty string for the provisioned login.
# The default interactive shell starts in the account's own home.
workspace_shell() {
    local name=$1 user=$2 details id identity= uid gid
    if [[ -n $user ]]; then
        workspace_run "$name" "$user" true /bin/bash -i
        return
    fi
    workspace_backend || return
    details=$(workspace_container_id "$name" shell-user) || return
    id=${details%%$'\n'*}
    if [[ $details == *$'\n'* ]]; then identity=${details#*$'\n'}; fi
    IFS=: read -r user uid gid <<<"$identity"
    if ! workspace_valid_login "$user" || [[ ! $uid =~ ^[1-9][0-9]{0,9}$ ||
        ! $gid =~ ^[1-9][0-9]{0,9}$ || $identity != "$user:$uid:$gid" ]]; then
        workspace_error 'this workspace has no provisioned shell account; use --as USER explicitly or create a new workspace'
        return
    fi
    engine_run_command "$id" 0 true /usr/local/bin/b9r-workspace-helper shell "$user" "$uid" "$gid"
}

# $1: verified workspace ID; $2: name; $3: operation. Caller holds the lock.
workspace_delete_container() {
    local id=$1 name=$2 mode=$3
    workspace_run_hooks pre-down "$name" "$id" "$mode" || return
    engine_remove_container "$id" || return
    workspace_run_hooks post-down "$name" "$id" "$mode" || {
        workspace_error "workspace $name was removed, but a post-down hook failed"
        return 1
    }
}

# $1: workspace name. Checks ownership, forcibly removes it, and prints its name
# on success.
workspace_remove() (
    local name=$1 id lock_fd
    exec {lock_fd}<"$B9R_ROOT/lib"
    flock -x "$lock_fd" || return
    trap 'flock -u "$lock_fd" || :' EXIT
    workspace_backend || return
    id=$(workspace_container_id "$name") || return
    workspace_delete_container "$id" "$name" rm || return
    printf '%s\n' "$name"
)
