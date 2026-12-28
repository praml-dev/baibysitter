#!/usr/bin/env bash

workspace_root=${BASH_SOURCE[0]%/*}
[[ $workspace_root != "${BASH_SOURCE[0]}" ]] || workspace_root=.
workspace_root=$(cd -- "$workspace_root/.." && pwd)
source "$workspace_root/lib/config.sh"
source "$workspace_root/lib/images.sh"

# No arguments. Loads the checkout's config and sources the selected adapters.
workspace_backend() {
    b9r_load_config "$workspace_root/config.sh" || return
    workspace_load_adapters
}

# No arguments. Validates B9R_ENGINE/B9R_RUNTIME and sources their adapters
# from $workspace_root into the caller's shell.
workspace_load_adapters() {
    b9r_validate_backend "$B9R_ENGINE" "$B9R_RUNTIME" || return
    if ! command -v "$B9R_ENGINE" >/dev/null; then
        workspace_error "$B9R_ENGINE is not installed. Run b9r setup to install it."
        return
    fi
    source "$workspace_root/lib/engines/$B9R_ENGINE.sh"
    source "$workspace_root/lib/runtime.sh"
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

# $1: workspace name. Returns 0 for a valid name, or reports it and returns 1.
workspace_validate_name() {
    [[ $1 =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ ]] ||
        workspace_error "invalid environment name: $1"
}

# $1: explicit or selected workspace name. Diagnose missing selection before engine access.
workspace_require_name() {
    if [[ -z $1 ]]; then
        printf 'b9r: no active workspace; select one with b9r use or specify a workspace name.\n' >&2
        return 2
    fi
    workspace_validate_name "$1"
}

# Name and optional Go template for extra fields. Prints a verified container ID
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
    if [[ $managed != true || ( $actual_runtime != sysbox-runc && $actual_runtime != runsc && $actual_runtime != builtin ) ]]; then
        workspace_error "$1 is not a b9r-managed environment"; return
    fi
    printf '%s\n' "$id"
    if [[ $details == *$'\n'* ]]; then printf '%s\n' "${details#*$'\n'}"; fi
}

# $1: validated canonical image ID. Builds its recipe and prints the image reference.
workspace_build_image() {
    local recipe="$workspace_root/images/$1/Dockerfile" refresh_epoch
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

# $1: workspace name; $2: validated canonical image ID. Optional $3: probe
# (remove after readiness) or rebuild ($4: confirmed old ID; $5: prebuilt image).
# Prints the name on success; start, readiness, or account failures clean up
# the new container.
workspace_create() (
    local name=$1 image_id=$2 mode=${3-create} replace_id= image
    local id selected_runtime network= identity login uid gid shell_user= catalog_id=
    local -a proxy_options=()
    if [[ $mode == rebuild ]]; then
        replace_id=$4
        image=$5
    fi
    local dind_status=0 lock_fd saved_relays= stale_relays= relay_host relay_port relay_state post_status=0 relay_rows relay_id relay_workspace relay_target relay_target_port
    workspace_validate_name "$name" || exit 1
    identity=$(workspace_shell_identity) || exit 1
    read -r login uid gid <<<"$identity"
    exec {lock_fd}<"$workspace_root/lib"
    flock -x "$lock_fd" || exit 1
    trap 'flock -u "$lock_fd" || :' EXIT
    workspace_backend || exit $?
    runtime_require_available || exit 1
    selected_runtime=$(runtime_name)

    if [[ $B9R_ENGINE == docker ]]; then
        network=$(engine_ensure_workspace_network) || exit 1
        # Workspaces receive an automatically managed, unrestricted proxy.
        # Startup errors are fatal and visible; no workspace is recreated.
        bash "$workspace_root/proxies/squid/proxy.sh" || exit 1
        source "$workspace_root/lib/forward.sh"
        local relays relay target_name target_id
        relays=$(docker ps --all --filter "label=$forward_label=true" --format \
            '{{.Names}} {{.Label "dev.baibysitter.forward.workspace"}} {{.Label "dev.baibysitter.forward.target"}}') || exit 1
        while read -r relay target_name target_id; do
            if [[ $target_name == "$name" && ( -z $replace_id || $target_id != "$replace_id" ) ]]; then
                if forward_target_exists "$target_id"; then
                    workspace_error "stale forwarding rules reference $name; remove them before reusing the name"
                    exit 1
                else
                    local target_status=$?
                    if (( target_status != 1 )); then
                        workspace_error "cannot verify stale forwarding target for $name"
                        exit 1
                    fi
                fi
            fi
        done <<<"$relays"
    fi
    if [[ $mode != rebuild ]]; then
        image=$(workspace_build_image "$image_id") || exit 1
    fi
    if [[ -n $replace_id && $(workspace_container_id "$name") != "$replace_id" ]]; then
        workspace_error "workspace $name changed since confirmation; leaving it alone"
        exit 1
    fi
    if [[ $B9R_ENGINE == docker ]]; then
        if [[ -n $replace_id ]]; then
            saved_relays=$(forward_snapshot_workspace "$replace_id" "$name") || exit 1
            stale_relays=$(forward_snapshot_workspace '' "$name") || exit 1
            if [[ -n $stale_relays ]]; then
                if [[ -n $saved_relays ]]; then saved_relays+=$'\n'; fi
                saved_relays+=$stale_relays
            fi
        else
            saved_relays=$(forward_snapshot_workspace '' "$name") || exit 1
        fi
        if [[ -n $saved_relays ]]; then docker pull "$forward_image" >&2 || exit 1; fi
    fi
    if [[ -n $replace_id ]]; then
        workspace_delete_container "$replace_id" "$name" preserve-forwards || exit 1
    fi
    # A probe may run while an explicit proxy setup inventories the bridge.
    # Never advertise a provisioned account or recipe on a temporary container.
    if [[ $mode != probe ]]; then
        shell_user=$login:$uid:$gid
        catalog_id=$image_id
    fi
    if [[ $B9R_ENGINE == docker ]]; then
        proxy_options=(--env HTTP_PROXY=http://b9r-proxy-http:3128 --env HTTPS_PROXY=http://b9r-proxy-http:3128
            --env http_proxy=http://b9r-proxy-http:3128 --env https_proxy=http://b9r-proxy-http:3128
            --env NO_PROXY=localhost,127.0.0.1 --env no_proxy=localhost,127.0.0.1)
    fi
    id=$(engine_create_container "$name" "$selected_runtime" "$workspace_label" \
        "$image" "$network" "$shell_user" "$catalog_id" "${proxy_options[@]}") || exit 1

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
    engine_start_container "$id" || exit 1
    engine_wait_for_command 60 "$id" /bin/true ||
        { workspace_error 'the workspace did not become ready'; exit 1; }
    if [[ $B9R_ENGINE == docker ]]; then
        timeout --foreground --kill-after=2s 15s "$engine_command" exec --user 0 "$id" sh -ec \
            'printf "%s\n" '\''Acquire::http::Proxy "http://b9r-proxy-http:3128";'\'' '\''Acquire::https::Proxy "http://b9r-proxy-http:3128";'\'' > /etc/apt/apt.conf.d/90-b9r-http-proxy' || {
            workspace_error 'could not configure the workspace APT proxy'
            exit 1
        }
    fi
    if [[ $mode == probe ]]; then printf 'b9r: Workspace command check passed.\n' >&2; fi
    engine_provision_workspace_user "$id" "$login" "$uid" "$gid" ||
        { workspace_error "could not provision workspace account $login"; exit 1; }
    workspace_check_dind "$id" || dind_status=$?
    (( dind_status == 0 || dind_status == 2 )) || exit 1
    if [[ $mode == probe ]]; then
        engine_remove_container "$id" || exit 1
    fi
    # The workspace is complete. If key delivery is interrupted, keep the
    # workspace and let explicit setup repair it using the same assigned key.
    trap - EXIT
    if [[ $mode != probe && $B9R_ENGINE == docker ]]; then
        if ! bash "$workspace_root/proxies/cliproxyapi/proxy.sh" issue docker "$id" {lock_fd}<&-; then
            printf 'b9r: workspace %s was created, but inference setup failed; rerun b9r llm-proxy setup\n' "$name" >&2
            post_status=1
        fi
        if [[ -n $saved_relays ]]; then
            forward_network=$network
            while read -r relay_host relay_port relay_state; do
                relay_rows=$(forward_find "$relay_host") || { post_status=1; continue; }
                relay_id=
                while read -r relay_id relay_workspace relay_target relay_target_port; do
                    [[ $relay_workspace == "$name" && $relay_target_port == "$relay_port" ]] && break
                    relay_id=
                done <<<"$relay_rows"
                if [[ -z $relay_id ]] || ! forward_reconcile_relay "$relay_id" "$name" "$id" \
                    "$relay_host" "$relay_port" '' "$relay_state"; then
                    printf 'b9r: could not restore forwarding %s:%s:%s; retry with b9r update or recreate the workspace.\n' \
                        "$relay_host" "$name" "$relay_port" >&2
                    post_status=1
                fi
            done <<<"$saved_relays"
        fi
    fi
    (( post_status == 0 )) || exit "$post_status"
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
    details=$(workspace_container_id "$name" '{{with index .Config.Labels "dev.baibysitter.shell-user"}}{{.}}{{end}}') || return
    id=${details%%$'\n'*}
    if [[ $details == *$'\n'* ]]; then identity=${details#*$'\n'}; fi
    IFS=: read -r user uid gid <<<"$identity"
    if ! workspace_valid_login "$user" || [[ ! $uid =~ ^[1-9][0-9]{0,9}$ ||
        ! $gid =~ ^[1-9][0-9]{0,9}$ || $identity != "$user:$uid:$gid" ]]; then
        workspace_error 'this workspace has no provisioned shell account; use --as USER explicitly or create a new workspace'
        return
    fi
    # Sysbox may expose account changes only inside its mount namespace.
    engine_run_command "$id" "$uid:$gid" true /usr/bin/env "HOME=/home/$user" \
        /bin/bash -c 'cd -- "$HOME" && exec /bin/bash -i'
}

# $1: verified workspace ID; $2: its name. Caller holds the workspace lock.
workspace_delete_container() {
    local id=$1 name=$2 preserve_forwards=${3-}
    if [[ $B9R_ENGINE == docker ]]; then
        if ! bash "$workspace_root/proxies/cliproxyapi/proxy.sh" revoke docker "$id" {lock_fd}<&-; then
            printf 'b9r: warning: could not revoke the inference key for %s; rerun b9r llm-proxy setup to prune stale keys\n' "$name" >&2
        fi
        if [[ $preserve_forwards != preserve-forwards ]]; then
            source "$workspace_root/lib/forward.sh"
            forward_remove_workspace "$id" "$name" || return
        fi
    fi
    engine_remove_container "$id"
}

# $1: workspace name. Checks ownership, forcibly removes it, and prints its name
# on success.
workspace_remove() (
    local name=$1 id lock_fd
    exec {lock_fd}<"$workspace_root/lib"
    flock -x "$lock_fd" || return
    trap 'flock -u "$lock_fd" || :' EXIT
    workspace_backend || return
    id=$(workspace_container_id "$name") || return
    workspace_delete_container "$id" "$name" || return
    printf '%s\n' "$name"
)
