#!/usr/bin/env bash
set -euo pipefail

proxy_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$proxy_dir/../../lib/defaults.sh"
proxy_name=b9r-proxy-llm
proxy_volume=b9r-proxy-llm-data
proxy_image=$B9R_DEFAULT_CLIPROXY_IMAGE:$B9R_DEFAULT_CLIPROXY_VERSION
proxy_label=dev.baibysitter.proxy=cliproxyapi
proxy_label_format='{{index .Labels "dev.baibysitter.proxy"}}'
proxy_previous="$proxy_name-previous"
proxy_replacement="$proxy_name-replacement"
proxy_endpoint=

# Args: message words. Prints them with the proxy name to stderr and returns 1.
proxy_error() { printf 'b9r: %s: %s\n' "$proxy_name" "$*" >&2; return 1; }

# Keep the operation lock in b9r, not in the engine or a daemon it starts.
# In particular, a Podman start can leave children alive after the CLI exits.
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

# $1: GNU timeout duration (e.g. 10s); $2 onward: arguments for $engine.
proxy_engine() {
    local duration=$1
    shift
    if [[ -n $proxy_endpoint ]]; then
        proxy_invoke timeout --foreground --kill-after=5s "$duration" env -u DOCKER_HOST -u DOCKER_CONTEXT \
            docker --host "$proxy_endpoint" "$@"
    else
        proxy_invoke timeout --foreground --kill-after=5s "$duration" "$engine" "$@"
    fi
}

# Sets $proxy_id and $proxy_state. An absent container is not an engine error.
proxy_inspect() {
    local details names owner
    proxy_id=
    proxy_state=missing
    if details=$(proxy_engine 10s container inspect --format \
        '{{.Id}} {{.State.Status}} {{index .Config.Labels "dev.baibysitter.proxy"}}' \
        "$proxy_name" 2>/dev/null); then
        read -r proxy_id proxy_state owner <<<"$details"
        [[ $owner == cliproxyapi ]] || proxy_error 'the container name is already in use'
        return
    fi

    names=$(proxy_engine 10s container ls --all --format '{{.Names}}') || return
    if grep -Fxq -- "$proxy_name" <<<"$names"; then
        proxy_error 'could not inspect the existing container'
    fi
}

# $1: inspect port map. Prints one mapping per line, without reading config.
proxy_ports() {
    local host_ip=HostIp
    if [[ $engine == podman ]]; then host_ip=HostIP; fi
    proxy_engine 10s container inspect --format \
        "{{range \$port, \$bindings := $1}}{{range \$bindings}}{{printf \"%s:%s -> %s\\n\" .$host_ip .HostPort \$port}}{{end}}{{end}}" \
        "$proxy_id"
}

# Prints the standard local socket, or nothing if the selected connection is remote or nonstandard.
proxy_local_endpoint() {
    local endpoint
    [[ $engine == docker ]] || return 0
    case ${DOCKER_HOST-} in
        ''|unix:///run/docker.sock|unix:///var/run/docker.sock) ;;
        *) return 0 ;;
    esac
    endpoint=$(proxy_engine 10s context inspect --format '{{.Endpoints.docker.Host}}') || return
    case "$endpoint" in
        unix:///var/run/docker.sock|unix:///run/docker.sock) printf '%s\n' "$endpoint" ;;
    esac
}

# $1: requested bind (empty for default). Prints the bind for a NEW proxy.
proxy_select_publish() {
    local requested=$1 endpoint
    if [[ $requested == none ]]; then return 0; fi
    endpoint=$(proxy_local_endpoint) || return
    if [[ -n $endpoint ]]; then
        printf '%s\n' "${requested:-127.0.0.1:8317}"
    elif [[ -n $requested ]]; then
        proxy_error 'host publication is only supported on the standard local Docker socket; use --publish none'
    fi
}

# Staging names keep other checkouts from taking over an interrupted replacement.
proxy_require_no_replacement() {
    local names
    [[ $engine == docker ]] || return 0
    names=$(proxy_engine 10s container ls --all --format '{{.Names}}') || return
    if grep -Fxq -e "$proxy_previous" -e "$proxy_replacement" <<<"$names"; then
        proxy_error 'a proxy replacement is in progress or interrupted; inspect the -previous and -replacement containers'
    fi
}

# Checks ownership, then seeds the config before a service container can start.
# Retrying after a pull, seed, or create failure cannot overwrite an existing config.
proxy_prepare_volume() {
    local owner names
    if ! owner=$(proxy_engine 10s volume inspect --format "$proxy_label_format" \
        "$proxy_volume" 2>/dev/null); then
        names=$(proxy_engine 10s volume ls --format '{{.Name}}') || return
        if grep -Fxq -- "$proxy_volume" <<<"$names"; then
            proxy_error 'could not inspect the existing data volume'; return
        fi
        proxy_engine 10s volume create --label "$proxy_label" "$proxy_volume" >/dev/null || return
        owner=$(proxy_engine 10s volume inspect --format "$proxy_label_format" "$proxy_volume") || return
    fi
    if [[ $owner != cliproxyapi ]]; then
        proxy_error "volume $proxy_volume is already in use"; return
    fi

    if ! proxy_engine 180s container run --rm --interactive --network none \
        --mount "type=volume,source=$proxy_volume,target=/data" \
        --entrypoint /bin/bash "$proxy_image" -ec '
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

# Name, image, network, bind, empty management override (yes or empty), then extra create flags.
# Prints the ID of a stopped service container; it never seeds the volume.
proxy_create_service() {
    local name=$1 image=$2 network=$3 bind=$4 management_override=$5
    local options=()
    shift 5
    if [[ -n $bind ]]; then options+=(--publish "$bind:8317/tcp"); fi
    if [[ -n $network ]]; then options+=(--network "$network"); fi
    options+=(--mount "type=volume,source=$proxy_volume,target=/data")
    if [[ $management_override == yes ]]; then options+=(--env MANAGEMENT_PASSWORD=); fi

    proxy_engine 180s container create "$@" \
        --name "$name" --label "$proxy_label" --restart unless-stopped "${options[@]}" \
        --entrypoint /CLIProxyAPI/CLIProxyAPI "$image" --config /data/config.yaml
}

# $1: requested bind. Creates a stopped proxy and sets $proxy_id on success.
proxy_create() {
    local network= bind
    bind=$(proxy_select_publish "$1") || return
    if [[ $engine == docker ]]; then
        source "$proxy_dir/../../lib/engines/docker.sh"
        network=$(proxy_invoke engine_ensure_workspace_network) || return
    fi
    proxy_prepare_volume || return

    printf 'Creating %s (%s)…\n' "$proxy_name" "$proxy_image" >&2
    proxy_id=$(proxy_create_service "$proxy_name" "$proxy_image" "$network" "$bind" yes)
}

# $1: timeout for a TCP readiness check inside the managed container.
# Does not read credentials or test provider sign-in.
proxy_probe() {
    proxy_engine 20s container exec "$proxy_id" timeout "$1" bash -c '
        until (: </dev/tcp/127.0.0.1/8317) 2>/dev/null; do sleep 1; done
    ' >/dev/null 2>&1
}

# $1: requested bind. Starts/reuses without replacing existing wiring or data.
proxy_setup() {
    local lock_fd workspace_lock_fd endpoint actual expected=
    endpoint=$(proxy_local_endpoint) || return
    if [[ -n $endpoint ]]; then
        proxy_endpoint=$endpoint
        # Same order as workspace create/rm: workspace lifecycle, then proxy.
        exec {workspace_lock_fd}<"$proxy_dir/../../lib/workspace.sh" || return
        flock -x "$workspace_lock_fd" || return
    fi
    exec {lock_fd}<"$proxy_dir" || return
    flock -n "$lock_fd" || { proxy_error 'another proxy operation is in progress'; return; }
    proxy_require_no_replacement && proxy_inspect || return
    if [[ $proxy_state != missing && -n $1 ]]; then
        if [[ $1 != none ]]; then expected="$1 -> 8317/tcp"; fi
        actual=$(proxy_ports .HostConfig.PortBindings) || return
        if [[ $actual != "$expected" ]]; then
            proxy_error 'requested --publish conflicts with existing bindings; run b9r llm-proxy status'; return
        fi
    fi
    case "$proxy_state" in
        missing) proxy_create "$1" || return ;;
        created|exited|stopped|configured|running) ;;
        *) proxy_error "container is $proxy_state"; return ;;
    esac
    if [[ $proxy_state != running ]]; then
        proxy_engine 30s container start "$proxy_id" >/dev/null || return
    fi
    proxy_probe 15s || { proxy_error 'port 8317 did not become ready'; return; }
    if [[ -n $endpoint ]]; then
        source "$proxy_dir/workspace-keys.sh"
        proxy_workspace_update sync || return
    fi
    printf '%s is running.\n' "$proxy_name"
}

# No arguments. Print the normalized local target image ID, or fail silently.
proxy_target_image() {
    local image
    image=$(proxy_engine 10s image inspect --format '{{.Id}}' "$proxy_image" 2>/dev/null) || return
    [[ ${image#sha256:} =~ ^[0-9a-f]{64}$ ]] || return 1
    printf '%s\n' "${image#sha256:}"
}

# No arguments. Never starts or configures anything; absent proxy is optional.
proxy_status() {
    local bindings image target port_map=.HostConfig.PortBindings
    proxy_inspect || return
    if [[ $proxy_state == missing ]]; then
        proxy_require_no_replacement || return
        printf '%s: unconfigured (optional); run b9r llm-proxy setup to opt in.\n' "$proxy_name"
        return
    fi
    if [[ $proxy_state == running ]]; then port_map=.NetworkSettings.Ports; fi
    bindings=$(proxy_ports "$port_map") || return
    if [[ -n $bindings ]]; then
        printf '%s host publication:\n%s\n' "$proxy_name" "$bindings"
    else
        printf '%s: no host publication.\n' "$proxy_name"
    fi
    if image=$(proxy_engine 10s container inspect --format '{{.Image}}' "$proxy_id" 2>/dev/null); then
        target=$(proxy_target_image) || target=
        if [[ -z $target ]]; then
            printf '%s: target image CLIProxyAPI %s is not available locally.\n' "$proxy_name" "$B9R_DEFAULT_CLIPROXY_VERSION"
        elif [[ ${image#sha256:} != "$target" ]]; then
            printf '%s: image is outdated (target CLIProxyAPI %s).\n' "$proxy_name" "$B9R_DEFAULT_CLIPROXY_VERSION"
        fi
    fi
    [[ $proxy_state == running ]] || { proxy_error "container is $proxy_state; run b9r llm-proxy setup"; return; }
    proxy_probe 2s || { proxy_error 'container is running but port 8317 is not ready'; return; }
    printf '%s is running (port 8317 ready).\n' "$proxy_name"
}

# No arguments. Confirms the container uses a known Baibysitter entrypoint.
# Accept the pre-#49 bootstrap, but don't rerun its config initialization on replacement.
proxy_check_entrypoint() {
    local launch legacy
    launch=$(proxy_engine 10s container inspect --format \
        '{{json .Config.Entrypoint}}{{println}}{{range .Config.Cmd}}{{println .}}{{end}}' "$proxy_id") || return
    if [[ $launch == '["/CLIProxyAPI/CLIProxyAPI"]'$'\n--config\n/data/config.yaml' ]]; then return 0; fi
    legacy=$(cat <<'BOOTSTRAP'
umask 077
mkdir -p /data/auth
if grep -Fq '"#INSERT_API_KEY_HERE"' /data/config.yaml; then
    key=$(od -An -N32 -tx1 /dev/urandom | tr -d '[:space:]')
    [ "${#key}" -eq 64 ]
    sed -i "s/#INSERT_API_KEY_HERE/$key/" /data/config.yaml
fi
chmod 600 /data/config.yaml
exec /CLIProxyAPI/CLIProxyAPI --config /data/config.yaml
BOOTSTRAP
)
    [[ $launch == '["/bin/sh"]'$'\n-ec\n'"$legacy" ]] || proxy_error 'cannot replace a proxy with a customized command'
}

# $1: full Docker container ID. Compares settings without displaying them.
# Ignore the generated hostname, image reference, known launch command and port bindings.
proxy_fingerprint() {
    local id=$1 snapshot config host
    local -a field=()
    snapshot=$(proxy_engine 10s container inspect --format \
        '{{json .Config}}{{println}}{{json .HostConfig}}{{println}}{{json .Config.Hostname}}{{println}}{{json .Config.Image}}{{println}}{{json .Config.Cmd}}{{println}}{{json .Config.Entrypoint}}{{println}}{{json .HostConfig.PortBindings}}' \
        "$id" 2>/dev/null) || return
    mapfile -t field <<<"$snapshot"
    [[ ${#field[@]} == 7 && ${field[2]} == "\"${id:0:12}\"" ]] || return 1
    config=${field[0]/"\"Hostname\":${field[2]}"/'"Hostname":null'}
    config=${config/"\"Image\":${field[3]}"/'"Image":null'}
    config=${config/"\"Cmd\":${field[4]}"/'"Cmd":null'}
    config=${config/"\"Entrypoint\":${field[5]}"/'"Entrypoint":null'}
    host=${field[1]/"\"PortBindings\":${field[6]}"/'"PortBindings":null'}
    # Docker can serialize the unset OOM-kill flag as null before start and false after start.
    host=${host/'"OomKillDisable":null'/'"OomKillDisable":false'}
    printf '%s\n' "$config" "$host" | sha256sum
}

# Verify the existing service has only its owned writable data volume.
proxy_require_data_volume() {
    local mount owner
    mount=$(proxy_engine 10s container inspect --format \
        '{{range .Mounts}}{{println .Type .Name .Destination .RW}}{{end}}' "$proxy_id") || return
    owner=$(proxy_engine 10s volume inspect --format "$proxy_label_format" "$proxy_volume") || return
    if [[ $mount != "volume $proxy_volume /data true" || $owner != cliproxyapi ]]; then
        proxy_error 'expected exactly the managed writable /data volume'
    fi
}

# No arguments. Verify the network and refuse to discard writable-layer data.
# Prints the original managed network ID for the replacement container.
proxy_replacement_network() {
    local network details changes
    proxy_require_data_volume || return
    network=$(proxy_engine 10s network inspect --format \
        '{{if and (eq .Name "b9r-workspaces") (eq .Driver "bridge") (eq (index .Labels "dev.baibysitter.network") "workspace")}}{{.Id}}{{end}}' \
        b9r-workspaces) || return
    details=$(proxy_engine 10s container inspect --format \
        '{{range $name, $net := .NetworkSettings.Networks}}{{println $name $net.NetworkID}}{{if or $net.IPAMConfig $net.Aliases $net.Links}}{{println "custom"}}{{end}}{{end}}' \
        "$proxy_id") || return
    if [[ ! $network =~ ^[0-9a-f]{64}$ || $details != "b9r-workspaces $network" ]]; then
        proxy_error 'cannot replace a proxy with a customized network'; return
    fi
    changes=$(proxy_engine 10s container diff "$proxy_id") || return
    case "$changes" in
        ''|'A /data'|'C /data') printf '%s\n' "$network" ;;
        *) proxy_error 'cannot replace a proxy with changes outside its data volume' ;;
    esac
}

# Args: source volume, destination volume, copy or restore. Only run while
# the service is stopped. Keep config and provider state inside Docker.
proxy_copy_data() {
    proxy_engine 180s container run --rm --pull never --network none \
        --mount "type=volume,source=$1,target=/source,readonly,volume-nocopy" \
        --mount "type=volume,source=$2,target=/target,volume-nocopy" \
        --entrypoint /bin/bash "$image" -ec '
            test -s /source/config.yaml
            if [[ $1 == restore ]]; then
                find /target -mindepth 1 -maxdepth 1 -exec rm -rf -- {} +
            fi
            cp -a -- /source/. /target/
        ' b9r-proxy-data "$3" >/dev/null 2>&1
}

# No arguments. An upgraded proxy must still reject unauthenticated inference.
proxy_probe_auth() {
    local script
    script=$(<"$proxy_dir/config-apply.sh")
    proxy_engine 10s container exec "$proxy_id" /bin/bash -c "$script"$'\n[[ $(workspace_inference_status "") == 401 ]]' \
        >/dev/null 2>&1
}

# EXIT handler for a replacement. Preserve the backup if rollback is incomplete.
proxy_replace_cleanup() {
    local status=$? original_name
    if [[ $committed == false ]]; then
        if [[ -n $replacement ]] && ! proxy_engine 30s container rm --force "$replacement" >/dev/null; then
            proxy_error "could not remove the replacement; original retained as $original${backup:+; backup volume $backup}"
            exit 1
        fi
        if [[ $needs_restore == true ]]; then
            if { [[ $data_needs_restore == false ]] || proxy_copy_data "$backup" "$proxy_volume" restore; } &&
                original_name=$(proxy_engine 10s container inspect --format '{{.Name}}' "$original") &&
                { [[ $original_name == "/$proxy_name" ]] ||
                  proxy_engine 10s container rename "$original" "$proxy_name"; } &&
                proxy_engine 30s container start "$original" >/dev/null &&
                { proxy_id=$original; proxy_probe 15s; }; then
                printf 'Restored the original proxy and its binding.\n' >&2
            else
                proxy_error "could not restore the original proxy $original${backup:+; backup volume $backup}"
                exit 1
            fi
        fi
    fi
    if [[ -n $backup ]] && ! proxy_engine 10s volume rm "$backup" >/dev/null; then
        proxy_error "could not remove the private backup volume $backup"
        exit 1
    fi
    exit "$status"
}

# $1: rebind (new IPv4 bind from $2) or update (retain the existing bind).
proxy_replace() (
    local mode=$1 bind=$2 endpoint lock_fd workspace_lock_fd actual expected= network image target= next_image override
    local original_settings replacement_settings original replacement= needs_restore=false committed=false
    local backup= data_needs_restore=false
    if [[ $mode == update ]] && ! command -v "$engine" >/dev/null; then return 0; fi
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
        exec {workspace_lock_fd}<"$proxy_dir/../../lib/workspace.sh" || return
        flock -x "$workspace_lock_fd" || return
    fi
    exec {lock_fd}<"$proxy_dir" || return
    flock -n "$lock_fd" || { proxy_error 'another proxy operation is in progress'; return; }
    proxy_require_no_replacement && proxy_inspect || return
    if [[ $proxy_state != running ]]; then
        if [[ $mode == update ]]; then
            if [[ $proxy_state != missing ]]; then
                printf '%s: update skipped because the proxy is %s; start it and rerun b9r llm-proxy update.\n' "$proxy_name" "$proxy_state"
            fi
            return 0
        fi
        proxy_error 'publish/unpublish require a running managed proxy; run b9r llm-proxy setup first'; return
    fi
    original=$proxy_id
    actual=$(proxy_ports .HostConfig.PortBindings) || return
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
    image=$(proxy_engine 10s container inspect --format '{{.Image}}' "$original") || return
    [[ $image =~ ^sha256:[0-9a-f]{64}$ ]] || { proxy_error 'could not identify the original proxy image'; return; }
    if [[ $mode == update ]]; then
        target=$(proxy_target_image) || target=
        if [[ ${image#sha256:} == "$target" ]]; then return 0; fi
    fi
    proxy_check_entrypoint || return
    network=$(proxy_replacement_network) || return
    override=$(proxy_engine 10s container inspect --format \
        '{{range .Config.Env}}{{if eq . "MANAGEMENT_PASSWORD="}}yes{{end}}{{end}}' "$original") || return
    original_settings=$(proxy_fingerprint "$original") ||
        { proxy_error 'could not verify standard proxy settings (including its default Docker hostname)'; return; }

    if [[ $mode == update && -z $target ]]; then
        proxy_engine 180s image pull "$proxy_image" || return
        target=$(proxy_target_image) || { proxy_error 'could not identify the target image after pulling'; return; }
        if [[ ${image#sha256:} == "$target" ]]; then return 0; fi
    fi

    trap proxy_replace_cleanup EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    next_image=$image
    if [[ -n $target ]]; then next_image=sha256:$target; fi
    replacement=$(proxy_create_service "$proxy_replacement" "$next_image" "$network" "$bind" "$override" --pull never) || return
    if ! replacement_settings=$(proxy_fingerprint "$replacement") || [[ $original_settings != "$replacement_settings" ]]; then
        proxy_error 'cannot recreate the proxy without changing its container settings'; return
    fi
    if [[ $mode == update ]]; then
        backup=$(proxy_engine 10s volume create --label dev.baibysitter.proxy-update=backup) || return
        printf '%s: installing CLIProxyAPI %s (private rollback volume: %s).\n' "$proxy_name" "$B9R_DEFAULT_CLIPROXY_VERSION" "$backup"
    fi
    needs_restore=true
    proxy_engine 30s container stop "$original" >/dev/null || return
    if [[ $mode == update ]] && ! proxy_copy_data "$proxy_volume" "$backup" copy; then
        proxy_error 'could not back up proxy data; update aborted'; return
    fi
    proxy_engine 10s container rename "$original" "$proxy_previous" || return
    proxy_engine 10s container rename "$replacement" "$proxy_name" || return
    if [[ $mode == update ]]; then data_needs_restore=true; fi
    proxy_engine 30s container start "$replacement" >/dev/null || return
    proxy_id=$replacement
    proxy_probe 15s || { proxy_error 'replacement did not become ready'; return; }
    if [[ $mode == update ]] && ! proxy_probe_auth; then
        proxy_error 'replacement did not reject unauthenticated inference'; return
    fi

    committed=true
    proxy_engine 30s container rm "$original" >/dev/null ||
        { proxy_error "replacement is active, but the stopped original $original could not be removed"; return; }
    printf '%s is running with %s.\n' "$proxy_name" "${bind:-no host publication}"
)

# Pass args and streams directly to CLIProxyAPI, not to an arbitrary container command.
proxy_cli_exec() {
    local lock_fd
    local options=(--interactive)
    if (( $# == 0 )); then proxy_error 'exec requires CLIProxyAPI arguments'; return 2; fi
    exec {lock_fd}<"$proxy_dir" || return
    flock -n "$lock_fd" || { proxy_error 'another proxy operation is in progress'; return; }
    proxy_require_no_replacement && proxy_inspect || return
    if [[ $proxy_state != running ]]; then
        proxy_error 'exec requires a running managed proxy; run b9r llm-proxy setup first'; return
    fi
    proxy_require_data_volume || return
    if [[ -t 0 && -t 1 && -t 2 ]]; then options+=(--tty); fi
    proxy_invoke "$engine" container exec "${options[@]}" "$proxy_id" \
        /CLIProxyAPI/CLIProxyAPI --config /data/config.yaml "$@"
}

case "$#:${1-}:${2-}" in
    *:exec:docker|*:exec:podman) engine=$2; shift 2; proxy_cli_exec "$@" ;;
    3:rebind:docker|3:rebind:podman) engine=$2; proxy_replace rebind "$3" ;;
    2:update:docker|2:update:podman) engine=$2; proxy_replace update '' ;;
    3:setup:docker|3:setup:podman) engine=$2; proxy_setup "$3" ;;
    2:status:docker|2:status:podman) engine=$2; proxy_status ;;
    3:issue:docker|3:revoke:docker)
        engine=$2
        source "$proxy_dir/workspace-keys.sh"
        proxy_workspace_change "$1" "$3" ;;
    2:management:docker|2:management:podman)
        engine=$2
        source "$proxy_dir/management.sh"
        proxy_management_enable ;;
    *) printf 'b9r: proxy requires the Docker or Podman engine.\n' >&2; exit 2 ;;
esac
