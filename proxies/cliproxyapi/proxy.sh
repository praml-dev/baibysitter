#!/usr/bin/env bash
set -euo pipefail

proxy_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$proxy_dir/../../lib/defaults.sh"
proxy_name=b9r-proxy-llm
proxy_volume=b9r-proxy-llm-data
proxy_image=$B9R_DEFAULT_CLIPROXY_IMAGE:$B9R_DEFAULT_CLIPROXY_VERSION
proxy_endpoint=
proxy_compose_project=b9r-proxy-llm
proxy_compose_file="$proxy_dir/compose.yaml"
proxy_relay_project=b9r-proxy-llm-relay
proxy_relay_file="$proxy_dir/compose-relay.yaml"
proxy_relay_image=$B9R_DEFAULT_FORWARD_IMAGE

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
    local details names owner project service
    proxy_id=
    proxy_state=missing
    proxy_health=none
    proxy_legacy=false
    if details=$(proxy_engine engine_proxy_inspect "$proxy_name" 2>/dev/null); then
        read -r proxy_id proxy_state owner project service proxy_health <<<"$details"
        [[ $owner == cliproxyapi ]] || { proxy_error 'the container name is already in use'; return; }
        if [[ $project == - && $service == - ]]; then
            proxy_legacy=true
        elif [[ $project != "$proxy_compose_project" || $service != cliproxyapi ]]; then
            proxy_error 'the service container is not managed by Compose; remove it and rerun setup'
            return
        fi
        return
    fi

    names=$(proxy_engine engine_proxy_names) || return
    if grep -Fxq -- "$proxy_name" <<<"$names"; then
        proxy_error 'could not inspect the existing container'
    fi
}

# Inspect the single Compose-owned Socat relay. Treat an unexpected second
# relay or a container with a foreign ownership label as a hard conflict.
proxy_relay_inspect() {
    local ids details owner
    proxy_relay_id=
    proxy_relay_state=missing
    proxy_relay_health=none
    ids=$(proxy_engine engine_proxy_relay_find "$proxy_relay_project") || return
    [[ -n $ids ]] || return 0
    if [[ $ids == *$'\n'* ]]; then proxy_error 'multiple Compose relay containers exist'; return; fi
    details=$(proxy_engine engine_proxy_relay_inspect "$ids") || return
    read -r proxy_relay_id proxy_relay_state proxy_relay_health owner <<<"$details"
    [[ $proxy_relay_id =~ ^[0-9a-f]{64}$ ]] || { proxy_error 'could not identify the Compose relay'; return; }
    [[ $owner == cliproxyapi ]] || proxy_error 'the Compose relay is not owned by CLIProxyAPI'
}

# Configured or active mappings for the Socat relay. Empty if it is absent.
proxy_relay_ports() {
    [[ -n $proxy_relay_id ]] || return 0
    proxy_engine engine_proxy_relay_ports "$proxy_relay_id" "$1"
}

# Reconcile the Compose relay to BIND, or remove it when BIND is empty.
proxy_relay_apply() {
    local bind=$1 ports
    proxy_relay_inspect || return
    if [[ -z $bind ]]; then
        [[ -z $proxy_relay_id ]] || proxy_engine engine_proxy_relay_remove "$proxy_relay_id"
        return
    fi
    proxy_engine engine_prepare_proxy_network || return
    proxy_engine engine_proxy_relay_up "$proxy_relay_file" "$proxy_relay_project" \
        "$proxy_relay_image" "$bind" "$proxy_name" 20 || return
    proxy_relay_inspect || return
    if [[ $proxy_relay_state != running || $proxy_relay_health != healthy ]]; then
        proxy_error 'the Compose relay did not become healthy'; return
    fi
    ports=$(proxy_relay_ports active) || return
    [[ $ports == "$bind -> 8317/tcp" ]] || proxy_error 'the Compose relay has an unexpected host binding'
}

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

proxy_compose_up() {
    proxy_engine engine_proxy_compose_up "$proxy_compose_file" "$proxy_compose_project" "$proxy_image" 30
}

# Remove only the pre-Compose service container; its separately named data
# volume stays in place and becomes the external Compose volume.
proxy_remove_legacy() {
    [[ $proxy_legacy == true ]] || return 0
    proxy_engine engine_proxy_remove_legacy "$proxy_id" || return
    proxy_legacy=false
    proxy_id=
    proxy_state=missing
    proxy_health=none
}

# $1: requested bind. Starts/reuses without replacing existing wiring or data.
proxy_setup() {
    set +ax
    local lock_fd workspace_lock_fd endpoint actual expected= tty_fd bind status=0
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
    proxy_inspect || return
    if [[ $proxy_state == missing ]]; then
        bind=$(proxy_select_publish "$1") || return
    else
        proxy_relay_inspect || return
        actual=$(proxy_relay_ports configured) || return
        if [[ -n $1 ]]; then
            bind=$(proxy_select_publish "$1") || return
            if [[ -n $proxy_relay_id ]]; then
                if [[ -n $bind ]]; then expected="$bind -> 8317/tcp"; fi
                if [[ $actual != "$expected" ]]; then
                    proxy_error 'requested --publish conflicts with existing bindings; run b9r llm-proxy status'; return
                fi
            fi
        else
            bind=${actual% -> 8317/tcp}
        fi
    fi
    case "$proxy_state" in
        missing) ;;
        created|exited|stopped|configured|running) ;;
        *) proxy_error "container is $proxy_state"; return ;;
    esac
    if [[ $proxy_legacy == true ]]; then
        proxy_check_entrypoint && proxy_require_data_volume || return
    fi
    proxy_invoke engine_prepare_proxy_network "$proxy_endpoint" || return
    if [[ $proxy_state == missing ]]; then proxy_prepare_volume || return; fi
    source "$proxy_dir/management.sh"
    proxy_management_configure "$management_password" || return
    unset management_password
    proxy_remove_legacy || return
    proxy_compose_up || {
        status=$?
        proxy_error 'Compose service did not become healthy; inspect it and retry setup' || :
        return "$status"
    }
    proxy_inspect || return
    [[ $proxy_state == running && $proxy_health == healthy ]] || {
        proxy_error "Compose service is $proxy_state with health $proxy_health"; return;
    }
    proxy_relay_apply "$bind" || return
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
        printf '%s: unconfigured (optional); run b9r llm-proxy setup to opt in.\n' "$proxy_name"
        return
    fi
    [[ $proxy_legacy != true ]] || {
        proxy_error 'service is not managed by Compose; run b9r llm-proxy setup to move it to Compose'
        return
    }
    proxy_relay_inspect || return
    if [[ $proxy_relay_state == running ]]; then port_map=active; fi
    bindings=$(proxy_relay_ports "$port_map") || return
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
    [[ $proxy_state == running ]] || { proxy_error "Compose service is $proxy_state; run b9r llm-proxy setup"; return; }
    [[ $proxy_health == healthy ]] || { proxy_error "Compose health is $proxy_health; run b9r llm-proxy setup"; return; }
    if [[ -n $proxy_relay_id && ( $proxy_relay_state != running || $proxy_relay_health != healthy ) ]]; then
        proxy_error 'the host relay is not healthy; run b9r llm-proxy setup'; return
    fi
    printf '%s is running (port 8317 ready).\n' "$proxy_name"
}

# No arguments. Confirms the container uses the Baibysitter entrypoint.
proxy_check_entrypoint() {
    local launch
    launch=$(proxy_engine engine_proxy_entrypoint "$proxy_id") || return
    [[ $launch == $'["/CLIProxyAPI/CLIProxyAPI"]\n["--config","/data/config.yaml"]' ]] ||
        proxy_error 'cannot update a proxy with a customized command'
}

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
        proxy_error 'workspace keys and update require the managed Docker network layout'
}

# No arguments. Verify standard mounts and refuse to discard writable-layer data.
proxy_check_update() {
    local changes
    proxy_require_data_volume || return
    proxy_network_layout no >/dev/null || return
    changes=$(proxy_engine engine_proxy_diff "$proxy_id") || return
    case "$changes" in
        ''|'A /data'|'C /data') return 0 ;;
        *) proxy_error 'cannot update a proxy with changes outside its data volume' ;;
    esac
}

proxy_update() (
    local endpoint lock_fd workspace_lock_fd image target=
    if ! command -v "$engine_command" >/dev/null; then return 0; fi
    endpoint=$(proxy_local_endpoint) || return
    if [[ -z $endpoint ]]; then
        printf '%s: automatic image updates are only available on the standard local Docker socket.\n' "$proxy_name"
        return 0
    fi
    proxy_endpoint=$endpoint
    exec {workspace_lock_fd}<"$proxy_dir/../../lib" || return
    flock -x "$workspace_lock_fd" || return
    exec {lock_fd}<"$proxy_dir" || return
    flock -n "$lock_fd" || { proxy_error 'another proxy operation is in progress'; return; }
    proxy_inspect || return
    if [[ $proxy_state == missing ]]; then return 0; fi
    if [[ $proxy_state != running ]]; then
        printf '%s: update skipped because the Compose service is %s; run b9r llm-proxy setup to start it.\n' \
            "$proxy_name" "$proxy_state"
        return 0
    fi
    proxy_check_entrypoint && proxy_check_update || return
    image=$(proxy_engine engine_proxy_container_image "$proxy_id") || return
    [[ -n $image ]] || { proxy_error 'could not identify the original proxy image'; return; }
    target=$(proxy_target_image) || target=
    if [[ $proxy_legacy != true && -n $target && ${image#sha256:} == "${target#sha256:}" ]]; then return 0; fi
    if [[ -z $target ]]; then
        proxy_engine engine_proxy_compose_pull "$proxy_compose_file" "$proxy_compose_project" "$proxy_image" || return
        target=$(proxy_target_image) || { proxy_error 'could not identify the target image after pulling'; return; }
        if [[ $proxy_legacy != true && ${image#sha256:} == "${target#sha256:}" ]]; then return 0; fi
    fi
    printf '%s: installing CLIProxyAPI %s with the existing data volume.\n' \
        "$proxy_name" "$B9R_DEFAULT_CLIPROXY_VERSION"
    proxy_remove_legacy || return
    if ! proxy_compose_up; then
        proxy_error 'Compose update failed; inspect the service and retry with b9r llm-proxy setup'
        return 1
    fi
    proxy_inspect || return
    [[ $proxy_state == running && $proxy_health == healthy ]] || {
        proxy_error "updated Compose service is $proxy_state with health $proxy_health"; return;
    }
    printf '%s is running with CLIProxyAPI %s.\n' "$proxy_name" "$B9R_DEFAULT_CLIPROXY_VERSION"
)

# Rebinding changes only the Compose-managed Socat relay. The CLIProxyAPI
# container and its data volume stay untouched.
proxy_rebind() {
    local bind=$1 endpoint lock_fd workspace_lock_fd actual expected= previous status=0
    endpoint=$(proxy_local_endpoint) || return
    if [[ -z $endpoint ]]; then
        proxy_error 'publish/unpublish require the standard local Docker socket'; return
    fi
    proxy_endpoint=$endpoint
    exec {lock_fd}<"$proxy_dir" || return
    flock -n "$lock_fd" || { proxy_error 'another proxy operation is in progress'; return; }
    proxy_inspect || return
    [[ $proxy_legacy != true ]] || {
        proxy_error 'service is not managed by Compose; run b9r llm-proxy setup first'; return
    }
    if [[ $proxy_state != running ]]; then
        proxy_error 'publish/unpublish require a running managed proxy; run b9r llm-proxy setup first'; return
    fi
    [[ $proxy_health == healthy ]] || { proxy_error 'Compose service is not healthy; run b9r llm-proxy setup first'; return; }
    proxy_relay_inspect || return
    actual=$(proxy_relay_ports configured) || return
    if [[ -n $bind ]]; then expected="$bind -> 8317/tcp"; fi
    if [[ $actual == "$expected" ]]; then
        if [[ -z $bind ]]; then
            printf '%s already has no host publication.\n' "$proxy_name"
        elif [[ $proxy_relay_state == running && $proxy_relay_health == healthy ]]; then
            printf '%s already has the requested binding.\n' "$proxy_name"
        else
            proxy_relay_apply "$bind" || return
            printf '%s is running with host binding %s.\n' "$proxy_name" "$bind"
        fi
        return
    fi
    if [[ -z $bind ]]; then
        if [[ -z $proxy_relay_id ]]; then
            printf '%s already has no host publication.\n' "$proxy_name"; return
        fi
        proxy_engine engine_proxy_relay_remove "$proxy_relay_id" || return
        printf '%s is running with no host publication.\n' "$proxy_name"
        return
    fi
    proxy_relay_apply "$bind" || status=$?
    if (( status != 0 )); then
        if [[ -n $actual ]]; then
            previous=${actual% -> 8317/tcp}
            if ! proxy_relay_apply "$previous"; then
                proxy_error "could not restore the previous relay binding $previous"
                return 1
            fi
            printf 'b9r: new relay binding failed; restored %s.\n' "$previous" >&2
        elif ! proxy_relay_apply ''; then
            proxy_error 'could not remove the failed replacement relay'
            return 1
        else
            printf 'b9r: new relay binding failed; no host publication remains.\n' >&2
        fi
        return "$status"
    fi
    printf '%s is running with host binding %s.\n' "$proxy_name" "$bind"
}

# $1: rebind (new IPv4 bind from $2) or update the Compose service.
proxy_replace() {
    case $1 in
        rebind) proxy_rebind "$2" ;;
        update) proxy_update ;;
        *) proxy_error 'invalid proxy lifecycle operation'; return 2 ;;
    esac
}

# Pass args and streams directly to CLIProxyAPI, not to an arbitrary container command.
proxy_cli_exec() {
    local lock_fd
    local tty=false
    if (( $# == 0 )); then proxy_error 'exec requires CLIProxyAPI arguments'; return 2; fi
    exec {lock_fd}<"$proxy_dir" || return
    flock -n "$lock_fd" || { proxy_error 'another proxy operation is in progress'; return; }
    proxy_inspect || return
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
