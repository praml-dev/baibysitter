#!/usr/bin/env bash
set -euo pipefail

proxy_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$proxy_dir/../../lib/defaults.sh"
proxy_name=b9r-proxy-llm
proxy_volume=b9r-proxy-llm-data
proxy_image=$B9R_DEFAULT_CLIPROXY_IMAGE:$B9R_DEFAULT_CLIPROXY_VERSION
proxy_previous="$proxy_name-previous"
proxy_replacement="$proxy_name-replacement"
proxy_endpoint=

# Args: message words. Prints them with the proxy name to stderr and returns 1.
proxy_error() { printf 'b9r: %s: %s\n' "$proxy_name" "$*" >&2; return 1; }

# Keep the operation lock in b9r, not in the engine or a daemon it starts.
proxy_invoke() {
    if [[ -n ${workspace_lock_fd-} ]]; then
        if [[ -n ${lock_fd-} ]]; then "$@" {workspace_lock_fd}<&- {lock_fd}<&-
        else "$@" {workspace_lock_fd}<&-; fi
    elif [[ -n ${lock_fd-} ]]; then
        "$@" {lock_fd}<&-
    else
        "$@"
    fi
}

# Invoke a named engine operation on the selected endpoint without inheriting locks.
proxy_engine() {
    local operation=$1
    shift
    proxy_invoke "$operation" "$proxy_endpoint" "$@"
}

# Sets $proxy_id and $proxy_state. An absent container is not an engine error.
proxy_inspect() {
    local details names owner
    proxy_id=
    proxy_state=missing
    if details=$(proxy_engine engine_proxy_inspect "$proxy_name" 2>/dev/null); then
        read -r proxy_id proxy_state owner <<<"$details"
        [[ $owner == cliproxyapi ]] || proxy_error 'the container name is already in use'
        return
    fi

    names=$(proxy_engine engine_proxy_names) || return
    if grep -Fxq -- "$proxy_name" <<<"$names"; then
        proxy_error 'could not inspect the existing container'
    fi
}

# Configured or active port mappings.
proxy_ports() { proxy_engine engine_proxy_ports "$proxy_id" "$1"; }

proxy_local_endpoint() {
    proxy_invoke engine_standard_local_endpoint
}

# $1: requested bind (empty for default). Uses setup's selected endpoint.
proxy_select_publish() {
    local requested=$1
    if [[ $requested == none ]]; then return 0; fi
    if [[ -n $proxy_endpoint ]]; then
        printf '%s\n' "${requested:-127.0.0.1:8317}"
    elif [[ -n $requested ]]; then
        proxy_error 'host publication is only supported on the standard local Docker socket; use --publish none'
    fi
}

# Staging names keep other checkouts from taking over an interrupted replacement.
proxy_require_no_replacement() {
    local names
    names=$(proxy_engine engine_proxy_names) || return
    if grep -Fxq -e "$proxy_previous" -e "$proxy_replacement" <<<"$names"; then
        proxy_error 'a proxy replacement is in progress or interrupted; inspect the -previous and -replacement containers'
    fi
}

# Checks ownership, then seeds the config before a service container can start.
# Retrying after a pull, seed, or create failure cannot overwrite an existing config.
proxy_prepare_volume() {
    local owner names
    if ! owner=$(proxy_engine engine_proxy_volume_owner "$proxy_volume" 2>/dev/null); then
        names=$(proxy_engine engine_proxy_volume_names) || return
        if grep -Fxq -- "$proxy_volume" <<<"$names"; then
            proxy_error 'could not inspect the existing data volume'; return
        fi
        proxy_engine engine_proxy_volume_create "$proxy_volume" >/dev/null || return
        owner=$(proxy_engine engine_proxy_volume_owner "$proxy_volume") || return
    fi
    if [[ $owner != cliproxyapi ]]; then
        proxy_error "volume $proxy_volume is already in use"; return
    fi

    if ! proxy_engine engine_proxy_data_run 180s "$proxy_volume" "$proxy_image" true -ec '
            config=/data/config.yaml
            if [ -e "$config" ] || [ -L "$config" ]; then
                [ -f "$config" ] && [ -s "$config" ]
                exit $?
            fi
            umask 077
            mkdir -p /data/auth
            stage=$(mktemp /data/.b9r-config.XXXXXXXX)
            trap '\''rm -f -- "$stage"'\'' EXIT
            key=$(od -An -N32 -tx1 /dev/urandom | tr -d "[:space:]")
            [ "${#key}" -eq 64 ]
            while IFS= read -r line || [ -n "$line" ]; do
                printf "%s\n" "${line//\#INSERT_API_KEY_HERE/$key}"
            done >"$stage"
            [ -s "$stage" ]
            # Atomically install without replacing a config from another invocation.
            ln -T -- "$stage" "$config"
        ' <"$proxy_dir/config-template.yaml"; then
        proxy_error 'could not initialize or reuse the proxy config; no service container was started'
    fi
}

# Name, image, host bind, optional pull policy (default/never).
proxy_create_service() {
    proxy_engine engine_proxy_create "$1" "$2" "$3" "$proxy_volume" "${4-default}"
}

# $1: requested bind. Sets $proxy_id on success.
proxy_create() {
    local bind
    bind=$(proxy_select_publish "$1") || return
    proxy_invoke engine_prepare_proxy_network "$proxy_endpoint" || return
    proxy_prepare_volume || return

    printf 'Creating %s (%s)…\n' "$proxy_name" "$proxy_image" >&2
    proxy_id=$(proxy_create_service "$proxy_name" "$proxy_image" "$bind")
}

# $1: timeout for a TCP readiness check inside the managed container.
# Does not read credentials or test provider sign-in.
proxy_probe() {
    proxy_engine engine_proxy_exec 20s "$proxy_id" normal timeout "$1" bash -c '
        until (: </dev/tcp/127.0.0.1/8317) 2>/dev/null; do sleep 1; done
    ' >/dev/null 2>&1
}

# $1: requested bind. Starts/reuses without replacing existing wiring or data.
proxy_setup() {
    set +ax
    local lock_fd workspace_lock_fd endpoint actual expected= tty_fd
    local +x management_password
    local LC_ALL=C
    management_password=
    if { exec {tty_fd}<>/dev/tty; } 2>/dev/null && [[ -t $tty_fd ]]; then
        trap 'printf "\\nSetup cancelled.\\n" >&2; exit 130' INT
        printf 'Management password (empty to disable): ' >&"$tty_fd"
        if IFS= read -rs -u "$tty_fd" management_password; then :; else management_password=; fi
        printf '\n' >&"$tty_fd"
        trap - INT
        exec {tty_fd}>&-
        if [[ ${#management_password} -gt 72 || $management_password == *[![:print:]]* ||
              $management_password == ' '* || $management_password == *' ' ]]; then
            proxy_error 'use 1–72 printable ASCII characters without leading or trailing spaces'; return
        fi
    fi
    endpoint=$(proxy_local_endpoint) || return
    if [[ -n $endpoint ]]; then
        proxy_endpoint=$endpoint
        # Same order as workspace create/rm: workspace lifecycle, then proxy.
        exec {workspace_lock_fd}<"$proxy_dir/../../lib" || return
        flock -x "$workspace_lock_fd" || return
    fi
    exec {lock_fd}<"$proxy_dir" || return
    flock -n "$lock_fd" || { proxy_error 'another proxy operation is in progress'; return; }
    proxy_require_no_replacement && proxy_inspect || return
    if [[ $proxy_state != missing && -n $1 ]]; then
        if [[ $1 != none ]]; then expected="$1 -> 8317/tcp"; fi
        actual=$(proxy_ports configured) || return
        if [[ $actual != "$expected" ]]; then
            proxy_error 'requested --publish conflicts with existing bindings; run b9r llm-proxy status'; return
        fi
    fi
    case "$proxy_state" in
        missing) proxy_create "$1" || return ;;
        created|exited|stopped|configured|running) ;;
        *) proxy_error "container is $proxy_state"; return ;;
    esac
    source "$proxy_dir/management.sh"
    proxy_management_configure "$management_password" || return
    unset management_password
    if [[ $proxy_state != running ]]; then
        proxy_engine engine_proxy_start "$proxy_id" >/dev/null || return $?
    fi
    if ! proxy_probe 15s; then
        proxy_error 'port 8317 did not become ready'; return
    fi
    if [[ -n $endpoint ]]; then
        source "$proxy_dir/workspace-keys.sh"
        proxy_workspace_update sync || return
    fi
    printf '%s is running.\n' "$proxy_name"
}

# No arguments. Print the local target image ID, or fail silently.
proxy_target_image() {
    local image
    image=$(proxy_engine engine_proxy_target_image "$proxy_image" 2>/dev/null) || return
    [[ -n $image ]] || return 1
    printf '%s\n' "$image"
}

# No arguments. Never starts or configures anything; absent proxy is optional.
proxy_status() {
    local bindings image target port_map=configured
    proxy_inspect || return
    if [[ $proxy_state == missing ]]; then
        proxy_require_no_replacement || return
        printf '%s: unconfigured (optional); run b9r llm-proxy setup to opt in.\n' "$proxy_name"
        return
    fi
    if [[ $proxy_state == running ]]; then port_map=active; fi
    bindings=$(proxy_ports "$port_map") || return
    if [[ -n $bindings ]]; then
        printf '%s host publication:\n%s\n' "$proxy_name" "$bindings"
    else
        printf '%s: no host publication.\n' "$proxy_name"
    fi
    if image=$(proxy_engine engine_proxy_container_image "$proxy_id" 2>/dev/null); then
        target=$(proxy_target_image) || target=
        if [[ -z $target ]]; then
            printf '%s: target image CLIProxyAPI %s is not available locally.\n' "$proxy_name" "$B9R_DEFAULT_CLIPROXY_VERSION"
        elif [[ ${image#sha256:} != "${target#sha256:}" ]]; then
            printf '%s: image is outdated (target CLIProxyAPI %s).\n' "$proxy_name" "$B9R_DEFAULT_CLIPROXY_VERSION"
        fi
    fi
    [[ $proxy_state == running ]] || { proxy_error "container is $proxy_state; run b9r llm-proxy setup"; return; }
    proxy_probe 2s || { proxy_error 'container is running but port 8317 is not ready'; return; }
    printf '%s is running (port 8317 ready).\n' "$proxy_name"
}

# No arguments. Confirms the container uses the Baibysitter entrypoint.
proxy_check_entrypoint() {
    local launch
    launch=$(proxy_engine engine_proxy_entrypoint "$proxy_id") || return
    [[ $launch == $'["/CLIProxyAPI/CLIProxyAPI"]\n["--config","/data/config.yaml"]' ]] ||
        proxy_error 'cannot replace a proxy with a customized command'
}

# Compare standard Docker launch settings without exposing them.
proxy_fingerprint() { proxy_engine engine_proxy_fingerprint "$1"; }

# Verify the existing service has only its owned writable data volume.
proxy_require_data_volume() {
    local mount owner
    mount=$(proxy_engine engine_proxy_mounts "$proxy_id") || return
    owner=$(proxy_engine engine_proxy_volume_owner "$proxy_volume") || return
    if [[ $mount != "volume $proxy_volume /data true" || $owner != cliproxyapi ]]; then
        proxy_error 'expected exactly the managed writable /data volume'
    fi
}

# Verify the managed network layout; prints the workspace bridge ID.
proxy_network_layout() {
    proxy_engine engine_proxy_network_layout "$proxy_id" "${1-no}" ||
        proxy_error 'workspace keys and replacement require the managed Docker network layout'
}

# No arguments. Verify standard mounts and refuse to discard writable-layer data.
proxy_check_replacement() {
    local changes
    proxy_require_data_volume || return
    proxy_network_layout yes >/dev/null || return
    changes=$(proxy_engine engine_proxy_diff "$proxy_id") || return
    case "$changes" in
        ''|'A /data'|'C /data') return 0 ;;
        *) proxy_error 'cannot replace a proxy with changes outside its data volume' ;;
    esac
}

# Start the new image using the existing volume. If it fails, leave the new
# container available for inspection; do not bring back the previous image.
proxy_start_updated() {
    local status=0 problem
    proxy_engine engine_proxy_start "$proxy_id" >/dev/null || status=$?
    if (( status != 0 )); then
        problem="could not start the new proxy (exit $status)"
    elif ! proxy_probe 15s; then
        problem='the new proxy did not become ready'
        status=1
    else
        return 0
    fi
    if proxy_engine engine_proxy_stop "$proxy_id" >/dev/null; then
        proxy_error "$problem; the new proxy is stopped. Inspect it before retrying with b9r llm-proxy setup." || :
    else
        proxy_error "$problem; could not stop the new proxy, inspect it now." || :
    fi
    return "$status"
}

# Remove an unused replacement. Only a binding change can restore the old container.
proxy_replace_cleanup() {
    local status=$? original_name
    if [[ $committed == true ]]; then exit "$status"; fi
    if [[ -n $replacement ]] && ! proxy_engine engine_proxy_remove "$replacement" true >/dev/null; then
        proxy_error "could not remove the unused replacement $replacement"
        exit 1
    fi
    if [[ $needs_restore == true ]]; then
        if original_name=$(proxy_engine engine_proxy_container_name "$original") &&
            { [[ $original_name == "/$proxy_name" ]] ||
              proxy_engine engine_proxy_rename "$original" "$proxy_name"; } &&
            proxy_engine engine_proxy_start "$original" >/dev/null &&
            { proxy_id=$original; proxy_probe 15s; }; then
            printf 'Restored the original proxy and its binding.\n' >&2
        else
            proxy_error "could not restore the original proxy $original"
            exit 1
        fi
    fi
    exit "$status"
}

# $1: rebind (new IPv4 bind from $2) or update (retain the existing bind).
proxy_replace() (
    local mode=$1 bind=$2 endpoint lock_fd workspace_lock_fd actual expected= image target= next_image
    local original_settings replacement_settings original replacement= needs_restore=false committed=false
    if [[ $mode == update ]] && ! command -v "$engine_command" >/dev/null; then return 0; fi
    endpoint=$(proxy_local_endpoint) || return
    if [[ -z $endpoint ]]; then
        if [[ $mode == update ]]; then
            printf '%s: automatic image updates are only available on the standard local Docker socket.\n' "$proxy_name"
            return 0
        fi
        proxy_error 'publish/unpublish require the standard local Docker socket'; return
    fi
    # Pin all steps, including rollback, to the verified socket.
    proxy_endpoint=$endpoint
    if [[ $mode == update ]]; then
        exec {workspace_lock_fd}<"$proxy_dir/../../lib" || return
        flock -x "$workspace_lock_fd" || return
    fi
    exec {lock_fd}<"$proxy_dir" || return
    flock -n "$lock_fd" || { proxy_error 'another proxy operation is in progress'; return; }
    proxy_require_no_replacement && proxy_inspect || return
    if [[ $proxy_state != running ]]; then
        if [[ $mode == update ]]; then
            if [[ $proxy_state != missing ]]; then
                printf '%s: update skipped because the proxy is %s; run b9r llm-proxy setup to start it.\n' "$proxy_name" "$proxy_state"
            fi
            return 0
        fi
        proxy_error 'publish/unpublish require a running managed proxy; run b9r llm-proxy setup first'; return
    fi
    original=$proxy_id
    actual=$(proxy_ports configured) || return
    if [[ $mode == rebind ]]; then
        if [[ -n $bind ]]; then expected="$bind -> 8317/tcp"; fi
        if [[ $actual == "$expected" ]]; then
            printf '%s already has the requested binding.\n' "$proxy_name"; return
        fi
    else
        bind=${actual% -> 8317/tcp}
    fi
    if [[ -n $actual && ! $actual =~ ^[0-9.]+:[0-9]+\ \-\>\ 8317/tcp$ ]]; then
        proxy_error 'cannot replace a proxy with additional or non-IPv4 port mappings'; return
    fi
    image=$(proxy_engine engine_proxy_container_image "$original") || return
    [[ -n $image ]] || { proxy_error 'could not identify the original proxy image'; return; }
    if [[ $mode == update ]]; then
        target=$(proxy_target_image) || target=
        if [[ ${image#sha256:} == "${target#sha256:}" ]]; then return 0; fi
    fi
    proxy_check_entrypoint || return
    proxy_check_replacement || return
    original_settings=$(proxy_fingerprint "$original") ||
        { proxy_error 'could not verify standard proxy settings (including its default Docker hostname)'; return; }

    if [[ $mode == update && -z $target ]]; then
        proxy_engine engine_proxy_pull "$proxy_image" || return
        target=$(proxy_target_image) || { proxy_error 'could not identify the target image after pulling'; return; }
        if [[ ${image#sha256:} == "${target#sha256:}" ]]; then return 0; fi
    fi

    trap proxy_replace_cleanup EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    next_image=$image
    if [[ -n $target ]]; then next_image=$target; fi
    replacement=$(proxy_create_service "$proxy_replacement" "$next_image" "$bind" never) || return
    if ! replacement_settings=$(proxy_fingerprint "$replacement") || [[ $original_settings != "$replacement_settings" ]]; then
        proxy_error 'cannot recreate the proxy without changing its container settings'; return
    fi
    if [[ $mode == update ]]; then
        printf '%s: installing CLIProxyAPI %s with the existing data volume.\n' "$proxy_name" "$B9R_DEFAULT_CLIPROXY_VERSION"
    else
        needs_restore=true
    fi
    proxy_engine engine_proxy_stop "$original" >/dev/null || return
    if [[ $mode == update ]]; then
        # Release the service name without removing or copying its volume.
        proxy_engine engine_proxy_remove "$original" false >/dev/null || return
        committed=true
    else
        proxy_engine engine_proxy_rename "$original" "$proxy_previous" || return
    fi
    proxy_engine engine_proxy_rename "$replacement" "$proxy_name" ||
        { proxy_error "could not name the new proxy; inspect $proxy_replacement before retrying"; return; }
    proxy_id=$replacement

    if [[ $mode == update ]]; then
        proxy_start_updated || return
    else
        proxy_engine engine_proxy_start "$replacement" >/dev/null || return
        proxy_probe 15s || { proxy_error 'replacement did not become ready'; return; }
        committed=true
        proxy_engine engine_proxy_remove "$original" false >/dev/null ||
            { proxy_error "replacement is active, but the stopped original $original could not be removed"; return; }
    fi
    printf '%s is running with %s.\n' "$proxy_name" "${bind:-no host publication}"
)

# Pass args and streams directly to CLIProxyAPI, not to an arbitrary container command.
proxy_cli_exec() {
    local lock_fd
    local tty=false
    if (( $# == 0 )); then proxy_error 'exec requires CLIProxyAPI arguments'; return 2; fi
    exec {lock_fd}<"$proxy_dir" || return
    flock -n "$lock_fd" || { proxy_error 'another proxy operation is in progress'; return; }
    proxy_require_no_replacement && proxy_inspect || return
    if [[ $proxy_state != running ]]; then
        proxy_error 'exec requires a running managed proxy; run b9r llm-proxy setup first'; return
    fi
    proxy_require_data_volume || return
    if [[ -t 0 && -t 1 && -t 2 ]]; then tty=true; fi
    proxy_engine engine_proxy_cli_exec "$proxy_id" "$tty" "$@"
}

case "${2-}" in
    docker) source "$proxy_dir/../../lib/engines/docker.sh" ;;
    podman) source "$proxy_dir/../../lib/engines/podman.sh" ;;
    *) printf 'b9r: proxy requires the Docker engine.\n' >&2; exit 2 ;;
esac
case "$#:${1-}" in
    *:exec) shift 2; proxy_cli_exec "$@" ;;
    3:rebind) proxy_replace rebind "$3" ;;
    2:update) proxy_replace update '' ;;
    3:setup) proxy_setup "$3" ;;
    2:status) proxy_status ;;
    3:issue|3:revoke)
        source "$proxy_dir/workspace-keys.sh"
        proxy_workspace_change "$1" "$3" ;;
    *) printf 'b9r: invalid proxy action or arguments.\n' >&2; exit 2 ;;
esac
