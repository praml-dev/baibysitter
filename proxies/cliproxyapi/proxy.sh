#!/usr/bin/env bash
set -euo pipefail

proxy_dir="$B9R_ROOT/proxies/cliproxyapi"
source "$B9R_ROOT/lib/defaults.sh"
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
    if details=$(proxy_engine engine_proxy_inspect "$proxy_name" 2>/dev/null); then
        read -r proxy_id proxy_state owner project service proxy_health <<<"$details"
        [[ $owner == cliproxyapi ]] || { proxy_error 'the container name is already in use'; return; }
        if [[ $project != "$proxy_compose_project" || $service != cliproxyapi ]]; then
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

# $1: host bind, empty when the proxy is reachable only from workspaces.
# Query /v1/models inside the managed service container so remote Docker works too.
proxy_catalog_display() {
    local bind=$1 key response base_url
    key=$(proxy_management_client_key) || {
        printf 'Could not read the CLIProxyAPI model catalog; the proxy is running.\n' >&2
        return 0
    }
    response=$(printf '%s\n' "$key" | proxy_engine engine_proxy_exec 20s "$proxy_id" stdin \
        /bin/bash -c '
            set -e
            IFS= read -r key
            exec 3<>/dev/tcp/127.0.0.1/8317
            printf "GET /v1/models HTTP/1.0\r\nHost: localhost\r\nAuthorization: Bearer %s\r\nConnection: close\r\n\r\n" "$key" >&3
            cat <&3
        ') || {
        unset key
        printf 'Could not query CLIProxyAPI models; the proxy is running.\n' >&2
        return 0
    }
    unset key
    base_url="http://b9r-proxy-llm:8317"
    if [[ -n $bind ]]; then
        base_url="http://$bind"
        [[ $bind != 0.0.0.0:* ]] || base_url="http://127.0.0.1:${bind#*:}"
    fi
    printf '%s' "$response" | python3 -c '
import json
import sys

base_url = sys.argv[1]

def fail():
    print("Could not parse the CLIProxyAPI model catalog.")
    raise SystemExit(2)

raw = sys.stdin.buffer.read()
head, separator, body = raw.partition(b"\r\n\r\n")
if not separator:
    fail()
try:
    status = int(head.splitlines()[0].split()[1])
except (IndexError, ValueError):
    fail()
if status != 200:
    print(f"CLIProxyAPI model discovery returned HTTP {status}.")
    raise SystemExit(2)
if b"transfer-encoding: chunked" in head.lower():
    chunks = bytearray()
    while True:
        size_line, separator, body = body.partition(b"\r\n")
        if not separator:
            fail()
        try:
            size = int(size_line.split(b";", 1)[0], 16)
        except ValueError:
            fail()
        if size == 0:
            body = bytes(chunks)
            break
        if len(body) < size + 2 or body[size:size + 2] != b"\r\n":
            fail()
        chunks.extend(body[:size])
        body = body[size + 2:]
try:
    models = json.loads(body).get("data")
except (AttributeError, json.JSONDecodeError):
    fail()
if not isinstance(models, list):
    fail()
if not models:
    print("No provider endpoints or models are configured yet.")
    print("Add Codex with: b9r llm-proxy exec -- --codex-device-login")
    if sys.argv[2]:
        print("Add Anthropic/Claude with: b9r llm-proxy login claude")
    else:
        print("Add Anthropic/Claude with: b9r llm-proxy exec -- --claude-login")
    print("Other provider login options: https://github.com/router-for-me/CLIProxyAPI")
    raise SystemExit(0)

groups = {}
for item in models:
    if not isinstance(item, dict) or not item.get("id"):
        continue
    model = str(item["id"])
    owner = str(item.get("owned_by") or item.get("provider") or "other")
    kind = owner.lower()
    if kind in {"anthropic", "claude"} or model.lower().startswith("claude-"):
        label, route = "Anthropic / Claude Messages", "/v1/messages"
    elif kind in {"openai", "codex"} or model.lower().startswith(("gpt-", "o1-", "o3-", "o4-")):
        label, route = "OpenAI-compatible / Codex", "/v1"
    elif kind in {"google", "gemini"} or model.lower().startswith("gemini-"):
        label, route = "Google / Gemini", "/v1beta"
    else:
        label, route = f"{owner} (CLIProxyAPI)", "/v1"
    groups.setdefault((label, route), []).append(model)

print("Provider endpoints and available models:")
for (label, route), names in sorted(groups.items()):
    print(f"  {label}: {base_url}{route}")
    for name in sorted(set(names)):
        print(f"    {name}")
' "$base_url" "$proxy_endpoint" || {
        printf 'Could not display the CLIProxyAPI model catalog.\n' >&2
        return 0
    }
}

# $1: requested bind. Starts/reuses without replacing existing wiring or data.
proxy_setup() {
    set +ax
    local lock_fd workspace_lock_fd endpoint actual expected= tty_fd bind status=0 management_state= answer
    local management_action=keep
    local +x management_password
    local LC_ALL=C
    management_password=
    endpoint=$(proxy_local_endpoint) || return
    if [[ -n $endpoint ]]; then
        proxy_endpoint=$endpoint
        # Same order as workspace create/rm: workspace lifecycle, then proxy.
        exec {workspace_lock_fd}<"$B9R_ROOT/lib" || return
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
        missing|created|exited|stopped|configured|running) ;;
        *) proxy_error "container is $proxy_state"; return ;;
    esac
    source "$proxy_dir/management.sh"
    if { exec {tty_fd}<>/dev/tty; } 2>/dev/null && [[ -t $tty_fd ]]; then
        trap 'printf "\\nSetup cancelled.\\n" >&2; exit 130' INT
        management_state=$(proxy_management_state) || return
        if [[ $management_state == enabled ]]; then
            printf 'Management password is already set. Change it? [y/N]: ' >&"$tty_fd"
            if IFS= read -r -u "$tty_fd" answer; then :; else answer=; fi
            if [[ ${answer,,} == y || ${answer,,} == yes ]]; then
                management_action=configure
            fi
        else
            management_action=configure
        fi
        if [[ $management_action == configure ]]; then
            printf 'Management password (empty to disable): ' >&"$tty_fd"
            if IFS= read -rs -u "$tty_fd" management_password; then :; else management_password=; fi
            printf '\n' >&"$tty_fd"
            if [[ ${#management_password} -gt 72 || $management_password == *[![:print:]]* ||
                  $management_password == ' '* || $management_password == *' ' ]]; then
                proxy_error 'use 1–72 printable ASCII characters without leading or trailing spaces'; return
            fi
        fi
        trap - INT
        exec {tty_fd}>&-
    fi
    proxy_invoke engine_prepare_proxy_network "$proxy_endpoint" || return
    if [[ $proxy_state == missing ]]; then proxy_prepare_volume || return; fi
    if [[ $management_action == configure ]]; then
        proxy_management_configure "$management_password" || return
    fi
    unset management_password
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
    proxy_catalog_display "$bind"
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
        proxy_error "cannot ${1-update} a proxy with a customized command"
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
    exec {workspace_lock_fd}<"$B9R_ROOT/lib" || return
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
    if [[ -n $target && ${image#sha256:} == "${target#sha256:}" ]]; then return 0; fi
    if [[ -z $target ]]; then
        proxy_engine engine_proxy_compose_pull "$proxy_compose_file" "$proxy_compose_project" "$proxy_image" || return
        target=$(proxy_target_image) || { proxy_error 'could not identify the target image after pulling'; return; }
        if [[ ${image#sha256:} == "${target#sha256:}" ]]; then return 0; fi
    fi
    printf '%s: installing CLIProxyAPI %s with the existing data volume.\n' \
        "$proxy_name" "$B9R_DEFAULT_CLIPROXY_VERSION"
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
    local bind=$1 endpoint lock_fd workspace_lock_fd actual expected=
    endpoint=$(proxy_local_endpoint) || return
    if [[ -z $endpoint ]]; then
        proxy_error 'publish/unpublish require the standard local Docker socket'; return
    fi
    proxy_endpoint=$endpoint
    exec {lock_fd}<"$proxy_dir" || return
    flock -n "$lock_fd" || { proxy_error 'another proxy operation is in progress'; return; }
    proxy_inspect || return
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
    proxy_relay_apply "$bind" || return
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

# Uses proxy_browser_login's state; never touch the permanent proxy/relay.
proxy_browser_login_cleanup() {
    local status=$1
    trap - EXIT
    trap '' HUP INT TERM
    if ! proxy_engine engine_proxy_oauth_down "$login_file" "$project" "$proxy_relay_image" "$port" "$guest"; then
        printf 'b9r: could not fully remove the temporary OAuth login project %s.\n' "$project" >&2
        if (( status == 0 )); then status=1; fi
    fi
    exit "$status"
}

# Provider name. Open one local callback only while the native login runs.
# Call as the final operation: EXIT cleanup uses this function's local state.
proxy_browser_login() {
    local provider=$1 port flag endpoint lock_fd nonce project image expected relay guest= status=0
    local login_file="$proxy_dir/compose-oauth.yaml"
    case $provider in
        codex) port=1455; flag=--codex-login ;;
        claude) port=54545; flag=--claude-login ;;
        antigravity) port=51121; flag=--antigravity-login ;;
        *) proxy_error 'unsupported browser login provider'; return 2 ;;
    esac
    if [[ ! -t 0 || ! -t 1 || ! -t 2 ]]; then
        proxy_error 'browser login requires an interactive terminal'; return
    fi
    endpoint=$(proxy_local_endpoint) || return
    if [[ -z $endpoint ]]; then
        proxy_error 'browser login requires the standard local Docker socket; use llm-proxy exec for native login options'; return
    fi
    proxy_endpoint=$endpoint
    exec {lock_fd}<"$proxy_dir" || return
    flock -n "$lock_fd" || { proxy_error 'another proxy operation is in progress'; return; }
    proxy_inspect || return
    if [[ $proxy_state != running || $proxy_health != healthy ]]; then
        proxy_error 'browser login requires a healthy managed proxy; run b9r llm-proxy setup first'; return
    fi
    proxy_require_data_volume || return
    proxy_check_entrypoint 'start browser login for' || return
    proxy_engine engine_proxy_oauth_check_host || return
    image=$(proxy_engine engine_proxy_container_image "$proxy_id") || return
    if ! expected=$(proxy_target_image) || [[ $image != "$expected" ]]; then
        proxy_error 'browser login requires the configured CLIProxyAPI image; run b9r update or use llm-proxy exec'; return
    fi

    IFS= read -r nonce </proc/sys/kernel/random/uuid || return
    [[ $nonce =~ ^[0-9a-f-]{36}$ ]] || return 1
    project="b9r-oauth-$provider-$nonce"
    trap 'proxy_browser_login_cleanup "$?"' EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
    relay=$(proxy_engine engine_proxy_oauth_relay_up "$login_file" "$project" "$proxy_relay_image" "$port") || {
        status=$?
        printf 'b9r: could not start the browser callback on 127.0.0.1:%s; check whether the port is in use.\n' "$port" >&2
        exit "$status"
    }
    guest=$(proxy_engine engine_proxy_oauth_guest_create "$project" "$relay" "$image" "$proxy_volume" "$flag") || exit "$?"
    printf 'Open the login URL below in a browser on this machine. Callback: 127.0.0.1:%s\n' "$port"
    # Use wait so Bash can run signal traps while the client is attached.
    # Explicitly inherit stdin despite the asynchronous call.
    proxy_engine engine_proxy_oauth_guest_attach "$guest" <&0 &
    wait "$!" || status=$?
    exit "$status"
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
    docker) source "$B9R_ROOT/lib/engines/docker.sh" ;;
    podman) source "$B9R_ROOT/lib/engines/podman.sh" ;;
    *) printf 'b9r: proxy requires the Docker engine.\n' >&2; exit 2 ;;
esac
case "$#:${1-}" in
    *:exec) shift 2; proxy_cli_exec "$@" ;;
    3:login) proxy_browser_login "$3" ;;
    3:rebind) proxy_replace rebind "$3" ;;
    2:update) proxy_replace update '' ;;
    3:setup) proxy_setup "$3" ;;
    2:status) proxy_status ;;
    3:issue|3:revoke)
        source "$proxy_dir/workspace-keys.sh"
        proxy_workspace_change "$1" "$3" ;;
    *) printf 'b9r: invalid proxy action or arguments.\n' >&2; exit 2 ;;
esac
