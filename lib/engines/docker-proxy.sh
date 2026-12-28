#!/usr/bin/env bash
# Docker CLI mapping for the managed CLIProxyAPI service.
# Each operation accepts the selected socket (or empty for the default context).
# Only this adapter constructs engine options and inspection templates.
engine_proxy_call() {
    local socket=$1 duration=$2
    shift 2
    local -a engine_cli
    engine_cli_args "$socket"
    if [[ -n $duration ]]; then
        timeout --foreground --kill-after=5s "$duration" "${engine_cli[@]}" "$@"
    else
        "${engine_cli[@]}" "$@"
    fi
}

# Service name: ID, state, ownership label.
engine_proxy_inspect() {
    engine_proxy_call "$1" 10s container inspect --format \
        '{{.Id}} {{.State.Status}} {{index .Config.Labels "dev.baibysitter.proxy"}}' \
        "$2"
}

# List all container names.
engine_proxy_names() {
    engine_proxy_call "$1" 10s container ls --all --format '{{.Names}}'
}

# Volume name: owner label.
engine_proxy_volume_owner() {
    engine_proxy_call "$1" 10s volume inspect --format '{{index .Labels "dev.baibysitter.proxy"}}' \
        "$2"
}

# List volume names.
engine_proxy_volume_names() {
    engine_proxy_call "$1" 10s volume ls --format '{{.Name}}'
}

# Create a volume marked as managed CLIProxyAPI data.
engine_proxy_volume_create() {
    engine_proxy_call "$1" 10s volume create --label dev.baibysitter.proxy=cliproxyapi "$2"
}

# Image reference: local image ID.
engine_proxy_target_image() {
    engine_proxy_call "$1" 10s image inspect --format '{{.Id}}' "$2"
}

# Container ID: image ID.
engine_proxy_container_image() {
    engine_proxy_call "$1" 10s container inspect --format '{{.Image}}' "$2"
}

# Container ID: JSON entrypoint and command, on separate lines.
engine_proxy_entrypoint() {
    engine_proxy_call "$1" 10s container inspect --format \
        '{{json .Config.Entrypoint}}{{println}}{{json .Config.Cmd}}' "$2"
}

# Container ID: mount type, name, destination, writable flag.
engine_proxy_mounts() {
    engine_proxy_call "$1" 10s container inspect --format \
        '{{range .Mounts}}{{println .Type .Name .Destination .RW}}{{end}}' "$2"
}

# Container ID: writable layer changes.
engine_proxy_diff() {
    engine_proxy_call "$1" 10s container diff "$2"
}

# Container ID: name.
engine_proxy_container_name() {
    engine_proxy_call "$1" 10s container inspect --format '{{.Name}}' "$2"
}

# Socket, full container ID. Compares settings without displaying them.
# Ignore the generated hostname, image reference and port bindings.
engine_proxy_fingerprint() {
    local socket=$1 id=$2 snapshot config host
    local -a field=()
    snapshot=$(engine_proxy_call "$socket" 10s container inspect --format \
        '{{json .Config}}{{println}}{{json .HostConfig}}{{println}}{{json .Config.Hostname}}{{println}}{{json .Config.Image}}{{println}}{{json .HostConfig.PortBindings}}' \
        "$id" 2>/dev/null) || return
    mapfile -t field <<<"$snapshot"
    [[ ${#field[@]} == 5 && ${field[2]} == "\"${id:0:12}\"" ]] || return 1
    config=${field[0]/"\"Hostname\":${field[2]}"/'"Hostname":null'}
    config=${config/"\"Image\":${field[3]}"/'"Image":null'}
    host=${field[1]/"\"PortBindings\":${field[4]}"/'"PortBindings":null'}
    # Docker can serialize the unset OOM-kill flag as null before start and false after start.
    host=${host/'"OomKillDisable":null'/'"OomKillDisable":false'}
    printf '%s\n' "$config" "$host" | sha256sum
}

# Socket, container ID, strict check for aliases, IPAM and links (yes/no).
# Prints the workspace bridge ID for a managed Docker proxy.
engine_proxy_network_layout() {
    local socket=$1 id=$2 strict=$3 bridges network egress details
    local network_format='{{if and (eq .Scope "local") (eq .Driver "bridge")'
    network_format+=' (or (and (eq .Name "b9r-workspaces") .Internal (eq (index .Labels "dev.baibysitter.network") "workspace"))'
    network_format+=' (and (eq .Name "b9r-internet-bridge") (not .Internal) (eq (index .Labels "dev.baibysitter.network") "egress")))}}{{.Id}}{{end}}'
    bridges=$(engine_proxy_call "$socket" 10s network inspect --format "$network_format" b9r-workspaces b9r-internet-bridge) || return
    network=${bridges%%$'\n'*}
    egress=${bridges#*$'\n'}

    local format='{{range $name, $net := .NetworkSettings.Networks}}{{println $name $net.NetworkID}}'
    if [[ $strict == yes ]]; then
        format+='{{if or $net.IPAMConfig $net.Aliases $net.Links}}{{println "custom"}}{{end}}'
    fi
    details=$(engine_proxy_call "$socket" 10s container inspect --format "$format{{end}}" "$id") || return
    if [[ $bridges == *$'\n'* && $network =~ ^[0-9a-f]{64}$ && $egress =~ ^[0-9a-f]{64}$ &&
        $details == "b9r-internet-bridge $egress"$'\n'"b9r-workspaces $network" ]]; then
        printf '%s\n' "$network"
        return
    fi
    return 1
}

# Socket, container ID, configured/active port map. Prints one mapping per line, without reading config.
engine_proxy_ports() {
    local socket=$1 id=$2 map
    case $3 in
        configured) map=.HostConfig.PortBindings ;;
        active) map=.NetworkSettings.Ports ;;
        *) return 2 ;;
    esac
    engine_proxy_call "$socket" 10s container inspect --format \
        "{{range \$port, \$bindings := $map}}{{range \$bindings}}{{printf \"%s:%s -> %s\\n\" .HostIp .HostPort \$port}}{{end}}{{end}}" \
        "$id"
}

# Socket, name, image, host bind, volume, pull policy (default/never).
# Prints the ID of a stopped service container; it never seeds the volume.
engine_proxy_create() {
    local socket=$1 name=$2 image=$3 bind=$4 volume=$5 pull=$6
    local options=(--network name=b9r-internet-bridge,gw-priority=1 --network b9r-workspaces
        --sysctl net.ipv4.ip_forward=0)
    local pull_options=()
    case $pull in
        default) ;;
        never) pull_options=(--pull never) ;;
        *) return 2 ;;
    esac
    if [[ -n $bind ]]; then options+=(--publish "$bind:8317/tcp"); fi
    options+=(--mount "type=volume,source=$volume,target=/data")

    engine_proxy_call "$socket" 180s container create "${pull_options[@]}" \
        --name "$name" --label dev.baibysitter.proxy=cliproxyapi --restart unless-stopped "${options[@]}" \
        --env MANAGEMENT_PASSWORD= --entrypoint /CLIProxyAPI/CLIProxyAPI "$image" --config /data/config.yaml
}

# Lifecycle of an already authorized container.
engine_proxy_start() { engine_proxy_call "$1" 30s container start "$2"; }
engine_proxy_stop() { engine_proxy_call "$1" 30s container stop "$2"; }
engine_proxy_remove() {
    local options=()
    if [[ $3 == true ]]; then options+=(--force); fi
    engine_proxy_call "$1" 30s container rm "${options[@]}" "$2"
}
engine_proxy_rename() { engine_proxy_call "$1" 10s container rename "$2" "$3"; }
engine_proxy_pull() { engine_proxy_call "$1" 180s image pull "$2"; }

# Socket, duration, volume, image, stdin flag, guest command args.
# Helper container is removed automatically, has no network and only /data mounted.
engine_proxy_data_run() {
    local socket=$1 duration=$2 volume=$3 image=$4 interactive=$5
    shift 5
    local options=()
    if [[ $interactive == true ]]; then options+=(--interactive); fi
    engine_proxy_call "$socket" "$duration" container run --rm "${options[@]}" --network none \
        --mount "type=volume,source=$volume,target=/data" --entrypoint /bin/bash "$image" "$@"
}

# Socket, duration, container ID, mode (normal/stdin/root-stdin), guest command and args.
engine_proxy_exec() {
    local socket=$1 duration=$2 id=$3 mode=$4
    shift 4
    local options=()
    case $mode in
        normal) ;;
        stdin) options+=(--interactive) ;;
        root-stdin) options+=(--interactive --user 0) ;;
        *) return 2 ;;
    esac
    engine_proxy_call "$socket" "$duration" container exec "${options[@]}" "$id" "$@"
}

# Socket, container ID, tty boolean, CLIProxyAPI arguments.
engine_proxy_cli_exec() {
    local socket=$1 id=$2 tty=$3
    shift 3
    local options=(--interactive)
    if [[ $tty == true ]]; then options+=(--tty); fi
    engine_proxy_call "$socket" '' container exec "${options[@]}" "$id" \
        /CLIProxyAPI/CLIProxyAPI --config /data/config.yaml "$@"
}

# Compose-managed host relay. The application validates BIND and owns policy;
# this adapter keeps Compose flags, interpolation variables and Docker
# inspection templates behind the engine boundary.
engine_proxy_relay_up() {
    local socket=$1 file=$2 project=$3 image=$4 bind=$5 target=$6 wait=$7
    if [[ -z $image || ! $bind =~ ^[0-9.]+:[1-9][0-9]{0,4}$ ||
          ! $target =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ || ! $wait =~ ^[1-9][0-9]{0,3}$ ]]; then
        printf 'b9r: invalid Compose proxy relay configuration.\n' >&2
        return 2
    fi
    B9R_RELAY_IMAGE=$image B9R_RELAY_BIND=$bind B9R_RELAY_TARGET=$target \
        engine_compose_config "$socket" "$file" "$project" || return
    B9R_RELAY_IMAGE=$image B9R_RELAY_BIND=$bind B9R_RELAY_TARGET=$target \
        engine_compose_up "$socket" "$file" "$project" relay "$wait"
}

# Relay ID: ID, state, health, and ownership label.
engine_proxy_relay_inspect() {
    engine_proxy_call "$1" 10s container inspect --format \
        '{{.Id}} {{.State.Status}} {{if index .State "Health"}}{{index (index .State "Health") "Status"}}{{else}}none{{end}} {{index .Config.Labels "dev.baibysitter.proxy-relay"}}' \
        "$2"
}

# Compose project: container ID for its relay service, or empty when absent.
engine_proxy_relay_find() {
    [[ $2 =~ ^[a-z0-9][a-z0-9_-]*$ ]] || return 2
    engine_proxy_call "$1" 10s container ls --all \
        --filter "label=com.docker.compose.project=$2" \
        --filter label=com.docker.compose.service=relay --format '{{.ID}}'
}

# Relay ID and configured/active port map. Same record format as engine_proxy_ports.
engine_proxy_relay_ports() {
    engine_proxy_ports "$1" "$2" "$3"
}

# Relay ID: remove only a container carrying the CLIProxyAPI relay owner label.
engine_proxy_relay_remove() {
    local owner
    [[ $2 =~ ^[0-9a-f]{64}$ ]] || return 2
    owner=$(engine_proxy_call "$1" 10s container inspect --format \
        '{{index .Config.Labels "dev.baibysitter.proxy-relay"}}' "$2") || return
    if [[ $owner != cliproxyapi ]]; then
        printf 'b9r: refusing to remove a container not owned by the CLIProxyAPI relay.\n' >&2
        return 1
    fi
    engine_proxy_call "$1" 30s container rm --force "$2" >/dev/null
}

# Container ID: path, JSON args, network mode, environment entries.
engine_proxy_config_record() {
    engine_proxy_call "$1" 10s container inspect --format \
        '{{.Path}}{{println}}{{json .Args}}{{println}}{{.HostConfig.NetworkMode}}{{println}}{{range .Config.Env}}{{println}}{{end}}' \
        "$2"
}

# Workspace name/ID: ID, name, runtime, ownership, running flag, account, bridge ID.
engine_proxy_workspace_record() {
    engine_proxy_call "$1" 10s container inspect --format \
        '{{.Id}} {{.Name}} {{if eq (index .Config.Labels "dev.baibysitter.runtime") "builtin"}}builtin{{else}}{{.HostConfig.Runtime}}{{end}} {{index .Config.Labels "dev.baibysitter.managed"}} {{.State.Running}}{{with index .Config.Labels "dev.baibysitter.shell-user"}} {{.}}{{end}}{{with index .NetworkSettings.Networks "b9r-workspaces"}} {{.NetworkID}}{{end}}' "$2"
}

# List owned workspace names, for key synchronization.
engine_proxy_workspace_names() {
    engine_proxy_call "$1" 10s container ls --all --filter 'label=dev.baibysitter.managed=true' --format '{{.Names}}'
}
