#!/usr/bin/env bash
set -euo pipefail

proxy_name=b9r-proxy-llm
proxy_volume=b9r-proxy-llm-data
proxy_image=docker.io/eceasy/cli-proxy-api:v8.1.19
proxy_label=dev.baibysitter.proxy=cliproxyapi
proxy_label_format='{{index .Labels "dev.baibysitter.proxy"}}'
proxy_volume_created=false
proxy_password_seeded=false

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
        proxy_volume_created=true
        owner=$(proxy_engine 10s volume inspect --format "$proxy_label_format" "$proxy_volume") ||
            return
    fi
    [[ $owner == cliproxyapi ]] || proxy_error "volume $proxy_volume is already in use"
}

# No arguments. Creates a stopped proxy with its final network and port options.
# Stores the new container ID in $proxy_id on success.
proxy_create() {
    local bootstrap network endpoint template staged_config password_file
    local options=()
    if [[ $engine == docker ]]; then
        endpoint=$(proxy_engine 10s context inspect --format '{{.Endpoints.docker.Host}}') || return
        source "$(dirname -- "${BASH_SOURCE[0]}")/../../lib/engines/docker.sh"
        network=$(engine_ensure_workspace_network) || return
        options+=(--network "$network")
        case "$endpoint" in
            unix:///var/run/docker.sock|unix:///run/docker.sock)
                options+=(--publish 0.0.0.0:8317:8317/tcp) ;;
        esac
    fi
    proxy_prepare_volume || return

    # Seed a new volume from the tracked template before starting the proxy.
    # The engine client transfers the file without putting its contents in args.
    bootstrap=$(cat <<'BOOTSTRAP'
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
    printf 'Creating %s (%s)…\n' "$proxy_name" "$proxy_image" >&2
    proxy_id=$(proxy_engine 180s container create \
        --name "$proxy_name" --label "$proxy_label" --restart unless-stopped "${options[@]}" \
        --mount "type=volume,source=$proxy_volume,target=/data" \
        --entrypoint /bin/sh "$proxy_image" -ec "$bootstrap") || return
    if [[ $proxy_volume_created == true ]]; then
        template=$(dirname -- "${BASH_SOURCE[0]}")/config-template.yaml
        if [[ -n ${B9R_MANAGEMENT_PASSWORD-} ]]; then
            staged_config=$(mktemp) || return
            password_file=$(mktemp) || { rm -f -- "$staged_config"; return 1; }
            if ! (umask 077; printf '%s' "$B9R_MANAGEMENT_PASSWORD" >"$password_file") ||
                ! awk -v password_file="$password_file" '
                    BEGIN { if ((getline password < password_file) != 1) exit 2; gsub(/\047/, "\047\047", password) }
                    /^  secret-key:/ { print "  secret-key: \047" password "\047"; next }
                    { print }
                ' "$template" >"$staged_config"; then
                rm -f -- "$staged_config" "$password_file"
                proxy_error 'could not prepare the initial management password'
                return 1
            fi
            chmod 600 -- "$staged_config" "$password_file" || { rm -f -- "$staged_config" "$password_file"; return 1; }
            template=$staged_config
            proxy_password_seeded=true
        fi
        if ! proxy_engine 30s cp "$template" "$proxy_id:/data/config.yaml"; then
            rm -f -- "${staged_config-}" "${password_file-}"
            return 1
        fi
        rm -f -- "${staged_config-}" "${password_file-}"
    fi
}

# No arguments. Updates the mounted config and restarts the proxy. The password
# is read from the environment, then sent to the container over stdin.
proxy_set_management_password() {
    local password=$B9R_MANAGEMENT_PASSWORD
    local LC_ALL=C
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
        /^  secret-key:[[:space:]]*/ { print "  secret-key: \047" secret "\047"; next }
        { print }
AWK
        awk -v password_file="$password_file" -f /tmp/b9r-management.awk /data/config.yaml >"$stage"
        chmod 600 "$stage"
        mv -- "$stage" /data/config.yaml
        rm -f -- /tmp/b9r-management.awk
    ' || return
    proxy_engine 30s container restart "$proxy_id" >/dev/null
}

# No arguments. Waits for the proxy to listen, showing logs on failure.
proxy_wait_ready() {
    if proxy_engine 20s container exec "$proxy_id" timeout 15s bash -c '
        until (: </dev/tcp/127.0.0.1/8317) 2>/dev/null; do sleep 1; done
    '; then return 0; fi
    proxy_engine 10s container logs --tail 30 "$proxy_id" >&2 || :
    proxy_error 'port 8317 did not become ready'
}

# No arguments. Ensures the managed proxy is running without changing its wiring.
proxy_ensure() {
    proxy_inspect || return
    case "$proxy_state" in
        missing) proxy_create || return ;;
        created|exited|stopped|configured|running) ;;
        *) proxy_error "container is $proxy_state"; return ;;
    esac
    if [[ $proxy_state != running ]]; then
        proxy_engine 30s container start "$proxy_id" >/dev/null || return
    fi
    proxy_wait_ready || return
    if [[ -n ${B9R_MANAGEMENT_PASSWORD-} ]]; then
        if [[ $proxy_password_seeded != true ]]; then
            proxy_set_management_password && proxy_wait_ready || return
        fi
        printf 'Management dashboard enabled (port 8317, /management.html).\n'
    fi
    printf '%s is running.\n' "$proxy_name"
}

# No arguments. Prints fresh when setup will use the template, otherwise existing.
proxy_setup_mode() {
    proxy_inspect || return
    if [[ $proxy_state != missing ]] ||
        proxy_engine 10s volume inspect --format "$proxy_label_format" "$proxy_volume" >/dev/null 2>&1; then
        printf 'existing\n'
    else
        printf 'fresh\n'
    fi
}

# No arguments. Returns 0 if the managed proxy is running, nonzero otherwise.
# Does not start the proxy or probe its port.
proxy_status() {
    proxy_inspect || return
    [[ $proxy_state == running ]] || proxy_error "container is $proxy_state; run b9r setup"
}

if [[ $# != 2 || ( $1 != ensure && $1 != status && $1 != setup-mode ) || ( $2 != docker && $2 != podman ) ]]; then
    printf 'Usage: proxy.sh {ensure|status|setup-mode} {docker|podman}\n' >&2
    exit 2
fi
engine=$2
case "$1" in
    ensure) proxy_ensure ;;
    status) proxy_status ;;
    setup-mode) proxy_setup_mode ;;
esac
