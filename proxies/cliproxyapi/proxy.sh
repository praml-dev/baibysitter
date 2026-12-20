#!/usr/bin/env bash
set -euo pipefail

proxy_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

proxy_name=b9r-proxy-llm
proxy_volume=b9r-proxy-llm-data
proxy_image=docker.io/eceasy/cli-proxy-api:v8.1.19
proxy_label=dev.baibysitter.proxy=cliproxyapi
proxy_label_format='{{index .Labels "dev.baibysitter.proxy"}}'

# Args: message words. Prints them with the proxy name to stderr and returns 1.
proxy_error() { printf 'b9r: %s: %s\n' "$proxy_name" "$*" >&2; return 1; }

# $1: GNU timeout duration (e.g. 10s); $2 onward: arguments for $engine.
# Forwards command streams and returns timeout's status.
proxy_engine() {
    local duration=$1
    shift
    timeout --foreground --kill-after=5s "$duration" "$engine" "$@"
}

# No arguments. Sets $proxy_id and $proxy_state from the managed container,
# or leaves an empty ID and state missing if absent. Fails on name conflicts
# or engine errors that prevent determining the state.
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

    # Distinguish an absent container from an inaccessible engine or an inspect error.
    names=$(proxy_engine 10s container ls --all --format '{{.Names}}') || return
    if grep -Fxq -- "$proxy_name" <<<"$names"; then
        proxy_error 'could not inspect the existing container'
    fi
}

# No arguments. Creates $proxy_volume if needed and checks its ownership
# label. Returns nonzero if the volume cannot be prepared or is not owned.
proxy_prepare_volume() {
    local owner
    if ! owner=$(proxy_engine 10s volume inspect --format "$proxy_label_format" \
        "$proxy_volume" 2>/dev/null); then
        proxy_engine 10s volume create --label "$proxy_label" "$proxy_volume" >/dev/null ||
            return
        owner=$(proxy_engine 10s volume inspect --format "$proxy_label_format" "$proxy_volume") ||
            return
    fi
    [[ $owner == cliproxyapi ]] || proxy_error "volume $proxy_volume is already in use"
}

# No arguments. Prepares the data volume and creates a stopped proxy container.
# Stores the new container ID in $proxy_id on success.
proxy_create() {
    local bootstrap
    local options=()
    if [[ -n $proxy_network ]]; then options+=(--network "$proxy_network"); fi
    if [[ ${proxy_publish_local-} == true ]]; then options+=(--publish 0.0.0.0:8317:8317/tcp); fi
    proxy_prepare_volume || return

    # Initialize the engine-local volume from inside the container. Generated
    # credentials stay on the volume and are never passed as engine arguments.
    bootstrap=$(cat <<'BOOTSTRAP'
umask 077
mkdir -p /data/auth
if [ ! -e /data/config.yaml ]; then
    key=$(od -An -N32 -tx1 /dev/urandom | tr -d '[:space:]')
    [ "${#key}" -eq 64 ]
    stage=$(mktemp /data/.config.XXXXXXXX)
    trap 'rm -f -- "$stage"' EXIT
    cat >"$stage" <<CONFIG
server:
  host: ""
  port: 8317
access:
  api-keys:
    - "$key"
management:
  allow-remote: false
  secret-key: ""
  disable-control-panel: true
oauth:
  auth-dir: "/data/auth"
CONFIG
    mv -- "$stage" /data/config.yaml
    trap - EXIT
fi
exec /CLIProxyAPI/CLIProxyAPI --config /data/config.yaml
BOOTSTRAP
)
    printf 'Creating %s (%s)…\n' "$proxy_name" "$proxy_image" >&2
    proxy_id=$(proxy_engine 180s container create \
        --name "$proxy_name" --label "$proxy_label" --restart unless-stopped "${options[@]}" \
        --mount "type=volume,source=$proxy_volume,target=/data" \
        --entrypoint /bin/sh "$proxy_image" -ec "$bootstrap")
}

# No arguments. Connects a running proxy to $proxy_network if it is not attached.
# Leaves the existing container, its volume, and any other networks intact.
proxy_attach_workspace_network() {
    [[ -n $proxy_network ]] || return 0
    local format network_id
    printf -v format '{{with index .NetworkSettings.Networks "%s"}}{{.NetworkID}}{{end}}' "$engine_workspace_network_name"
    network_id=$(proxy_engine 10s container inspect --format "$format" "$proxy_id") || return
    if [[ -z $network_id ]]; then
        proxy_engine 15s network connect "$proxy_network" "$proxy_id"
    elif [[ $network_id != "$proxy_network" ]]; then
        proxy_error "attached to a different $engine_workspace_network_name network"
    fi
}

# No arguments. Recreates the managed proxy with direct Docker publication,
# preserving its named data volume and workspace network.
proxy_recreate_for_publish() {
    local binding mount networks old_loopback=false
    [[ ${proxy_publish_local-} == true && $proxy_state != missing ]] || return 0
    binding=$(proxy_engine 10s container inspect --format \
        '{{range $port, $bindings := .HostConfig.PortBindings}}{{range $bindings}}{{$port}}={{.HostIp}}:{{.HostPort}};{{end}}{{end}}' "$proxy_id") || return
    if [[ $binding == 8317/tcp=0.0.0.0:8317\; ]]; then return 0; fi
    if [[ $binding == 8317/tcp=127.0.0.1:8317\; ]]; then
        old_loopback=true
        if [[ ${B9R_SETUP_CHECK-} == 1 ]]; then
            proxy_error 'the existing loopback proxy needs approval before exposure on all IPv4 interfaces; run interactive b9r setup'
            return
        fi
        local answer
        if [[ ! -t 0 ]] || ! { read -r -p 'Expose the existing proxy on all IPv4 interfaces? [y/N] ' answer && [[ $answer == y || $answer == Y ]]; }; then
            proxy_error 'proxy exposure change was not approved'
            return
        fi
    elif [[ -n $binding ]]; then
        proxy_error "existing proxy publishes port 8317 as $binding; refusing to change it"
        return
    fi
    if [[ $old_loopback != true ]] && timeout --foreground 2s bash -c ': </dev/tcp/127.0.0.1/8317' 2>/dev/null; then
        proxy_error 'port 8317 is already in use; no container was replaced'
        return
    fi
    mount=$(proxy_engine 10s container inspect --format \
        '{{range .Mounts}}{{.Name}}:{{.Destination}};{{end}}' "$proxy_id") || return
    [[ $mount == "$proxy_volume:/data;" ]] || {
        proxy_error 'existing proxy does not use the managed data volume; refusing to recreate it'
        return
    }
    networks=$(proxy_engine 10s container inspect --format \
        '{{range $name, $network := .NetworkSettings.Networks}}{{$network.NetworkID}} {{end}}' "$proxy_id") || return
    if [[ -n $networks && $networks != "$proxy_network " && $networks != "$proxy_network" ]]; then
        proxy_error 'existing proxy has unexpected Docker networks; refusing to recreate it'
        return
    fi
    proxy_prepare_volume || return
    printf 'Recreating %s with 0.0.0.0:8317 publishing; its data volume is preserved…\n' "$proxy_name" >&2
    proxy_engine 30s container rm --force "$proxy_id" >/dev/null || return
    proxy_id=
    proxy_state=missing
    proxy_create || return
    proxy_state=created
}

# Args: none. Reads the new password from stdin, updates the mounted config,
# and restarts the same proxy container. The password is not passed in argv.
proxy_set_management_password() {
    local password=${B9R_MANAGEMENT_PASSWORD-}
    local LC_ALL=C
    [[ -n $password ]] || return 0
    unset B9R_MANAGEMENT_PASSWORD
    if [[ ${#password} -gt 72 || $password == *[![:print:]]* ]]; then
        proxy_error 'management password must be at most 72 printable ASCII characters'
        return
    fi
    printf '%s\n' "$password" | proxy_engine 30s container exec --interactive "$proxy_id" /bin/sh -ec '
        umask 077
        password_file=$(mktemp /tmp/.b9r-management-password.XXXXXXXX)
        stage=
        trap '\''rm -f -- "$stage" "$password_file"'\'' EXIT
        IFS= read -r secret
        printf "%s" "$secret" >"$password_file"
        stage=$(mktemp /data/.config.XXXXXXXX)
        cat >/tmp/b9r-management.awk <<'AWK'
        BEGIN {
            if ((getline secret < password_file) <= 0) exit 2
            gsub(/\047/, "\047\047", secret)
        }
        function finish_management() {
            if (!remote_found) print "  allow-remote: true"
            if (!secret_found) print "  secret-key: \047" secret "\047"
            if (!panel_found) print "  disable-control-panel: false"
        }
        /^management:[[:space:]]*($|#)/ {
            in_management=1; found_management=1; print; next
        }
        in_management && /^[^[:space:]#]/ {
            finish_management(); in_management=0
        }
        in_management && /^  allow-remote:[[:space:]]*/ {
            print "  allow-remote: true"; remote_found=1; next
        }
        in_management && /^  secret-key:[[:space:]]*/ {
            print "  secret-key: \047" secret "\047"; secret_found=1; next
        }
        in_management && /^  disable-control-panel:[[:space:]]*/ {
            print "  disable-control-panel: false"; panel_found=1; next
        }
        { print }
        END {
            if (in_management) finish_management()
            if (!found_management) {
                print "management:"
                print "  allow-remote: true"
                print "  secret-key: \047" secret "\047"
                print "  disable-control-panel: false"
            }
        }
AWK
        awk -v password_file="$password_file" -f /tmp/b9r-management.awk /data/config.yaml >"$stage"
        chmod 600 "$stage"
        mv -- "$stage" /data/config.yaml
        rm -f -- /tmp/b9r-management.awk
    ' || return
    unset password
    proxy_engine 30s container restart "$proxy_id" >/dev/null || return
    if [[ ${proxy_publish_local-} == true ]]; then
        printf 'Management dashboard enabled at http://127.0.0.1:8317/management.html (published on all IPv4 interfaces)\n'
    else
        printf 'Management API enabled on the selected Docker endpoint.\n'
    fi
}

# No arguments. Creates or starts the managed proxy as needed. Prints a
# success message once its port responds; returns nonzero on failure.
proxy_ensure() {
    proxy_inspect || return
    proxy_publish_local=false
    if [[ $engine == docker ]]; then
        local endpoint context
        if [[ -n ${DOCKER_CONTEXT-} || -z ${DOCKER_HOST-} ]]; then
            context=$(proxy_engine 10s context show) || return
            endpoint=$(proxy_engine 10s context inspect --format '{{.Endpoints.docker.Host}}' "$context") || return
        else endpoint=$DOCKER_HOST; fi
        case "$endpoint" in unix:///var/run/docker.sock|unix:///run/docker.sock) proxy_publish_local=true ;; esac
        source "$(dirname -- "${BASH_SOURCE[0]}")/../../lib/engines/docker.sh"
        proxy_network=$(engine_ensure_workspace_network) || return
    fi
    proxy_recreate_for_publish || return
    if [[ ${proxy_publish_local-} == true && $proxy_state == missing ]] &&
        timeout --foreground 2s bash -c ': </dev/tcp/127.0.0.1/8317' 2>/dev/null; then
        proxy_error 'port 8317 is already in use; no proxy was created'
        return
    fi
    case "$proxy_state" in
        missing) proxy_create || return ;;
        created|exited|stopped|configured|running) ;;
        *) proxy_error "container is $proxy_state"; return 1 ;;
    esac
    if [[ $proxy_state != running ]]; then
        proxy_engine 30s container start "$proxy_id" >/dev/null || return
    fi
    proxy_attach_workspace_network || return
    if ! proxy_engine 20s container exec "$proxy_id" timeout 15s bash -c '
        until (: </dev/tcp/127.0.0.1/8317) 2>/dev/null; do sleep 1; done
    '; then
        proxy_engine 10s container logs --tail 30 "$proxy_id" >&2 || :
        proxy_error 'port 8317 did not become ready'
        return 1
    fi
    proxy_set_management_password || return
    if ! proxy_engine 20s container exec "$proxy_id" timeout 15s bash -c '
        until (: </dev/tcp/127.0.0.1/8317) 2>/dev/null; do sleep 1; done
    '; then
        proxy_error 'proxy did not become ready after updating its management configuration'
        return 1
    fi
    printf '%s is running.\n' "$proxy_name"
}

# No arguments. Returns 0 if the managed proxy is running, nonzero otherwise.
# Does not start the proxy or probe its port.
proxy_status() {
    proxy_inspect || return
    [[ $proxy_state == running ]] || proxy_error "container is $proxy_state; run b9r setup"
}

if [[ ${B9R_PROXY_LIBRARY_ONLY-} != 1 ]]; then
    if [[ $# != 2 || ( $2 != docker && $2 != podman ) ]]; then
        printf 'Usage: proxy.sh {ensure|status} {docker|podman}\n' >&2
        exit 2
    fi
    engine=$2
    proxy_network=
    case "$1" in
        ensure) proxy_ensure ;;
        status) proxy_status ;;
        *) printf 'Usage: proxy.sh {ensure|status} {docker|podman}\n' >&2; exit 2 ;;
    esac
fi
