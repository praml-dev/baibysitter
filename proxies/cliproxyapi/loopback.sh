#!/usr/bin/env bash
# Sourced by proxy.sh for Docker. Credentials remain with CLIProxyAPI.

loopback_prefix=b9r-proxy-loopback
loopback_volume=$loopback_prefix-data
loopback_label=dev.baibysitter.proxy.loopback

# No arguments. Returns 0 for local system Docker, 1 for another endpoint,
# or 2 if the selected context could not be inspected.
loopback_local_docker() {
    local endpoint context
    if [[ -n ${DOCKER_CONTEXT-} || -z ${DOCKER_HOST-} ]]; then
        context=$(proxy_engine 10s context show) || return 2
        endpoint=$(proxy_engine 10s context inspect --format '{{.Endpoints.docker.Host}}' "$context") || return 2
    else
        endpoint=$DOCKER_HOST
    fi
    [[ $endpoint == unix:///var/run/docker.sock || $endpoint == unix:///run/docker.sock ]]
}

# No arguments. Checks or creates the owned volume carrying only the relay socket.
loopback_socket_volume() {
    local owner
    local format='{{index .Labels "dev.baibysitter.proxy.loopback"}}'
    if ! owner=$(proxy_engine 10s volume inspect --format "$format" "$loopback_volume" 2>/dev/null); then
        proxy_engine 10s volume create --label "$loopback_label=socket" "$loopback_volume" >/dev/null || return
        owner=$(proxy_engine 10s volume inspect --format "$format" "$loopback_volume") || return
    fi
    [[ $owner == socket ]] || proxy_error "volume $loopback_volume is not a managed relay volume"
}

# No arguments. Refuses to start a frontend on an already occupied loopback port.
loopback_require_free_port() {
    if timeout --foreground 2s bash -c ': </dev/tcp/127.0.0.1/8317' 2>/dev/null; then
        proxy_error '127.0.0.1:8317 is already in use; no container was replaced'
        return
    fi
}

# $1: frontend or backend. Starts only a matching managed container, or creates it.
# Shares an image build across roles and sets $loopback_role_id on success.
loopback_ensure_role() {
    local role=$1 name="$loopback_prefix-$1" details id state owner names
    local mount="type=volume,source=$loopback_volume,target=/relay"
    local options=() args=()
    if details=$(proxy_engine 10s container inspect --format \
        '{{.Id}} {{.State.Status}} {{index .Config.Labels "dev.baibysitter.proxy.loopback"}}' "$name" 2>/dev/null); then
        read -r id state owner <<<"$details"
        [[ $id =~ ^[0-9a-f]{64}$ && $owner == "$role" ]] || {
            proxy_error "$name is not a managed $role"
            return
        }
        case "$state" in
            running) loopback_role_id=$id; return 0 ;;
            created|exited|stopped|configured)
                if [[ $role == frontend ]]; then loopback_require_free_port || return; fi ;;
            *) proxy_error "$name is $state"; return ;;
        esac
    else
        names=$(proxy_engine 10s container ls --all --format '{{.Names}}') || return
        if grep -Fxq -- "$name" <<<"$names"; then
            proxy_error "could not inspect $name"
            return
        fi
        if [[ $role == frontend ]]; then
            loopback_require_free_port || return
            options=(--network host --tmpfs /tmp:rw,noexec,nosuid,nodev,size=16m,mode=1777 --entrypoint /usr/sbin/nginx)
            mount+=',readonly'
            args=(-e stderr -c /etc/b9r-loopback.conf -g 'daemon off;')
        else
            options=(--network "$proxy_network" --entrypoint /usr/bin/socat)
            args=('UNIX-LISTEN:/relay/llm.sock,unlink-early,fork,mode=0600' "TCP4:$proxy_name:8317,connect-timeout=5")
        fi
        if [[ -z $loopback_image ]]; then
            loopback_image=$(engine_build_image "$proxy_dir/Loopback.Dockerfile") || return
        fi
        id=$(proxy_engine 30s container create --name "$name" --label "$loopback_label=$role" \
            --runtime runc --restart unless-stopped --user 65534:65534 --read-only --cap-drop ALL \
            --security-opt no-new-privileges --mount "$mount" "${options[@]}" "$loopback_image" "${args[@]}") || return
        [[ $id =~ ^[0-9a-f]{64}$ ]] || { proxy_error "could not identify $name"; return; }
    fi
    proxy_engine 15s container start "$id" >/dev/null || return
    loopback_role_id=$id
}

# $1: backend relay ID. Waits for the upstream to reject an invalid inference key
# over the relay socket before starting a host listener.
loopback_require_auth() {
    local deadline=$((SECONDS + 10)) response status
    while (( SECONDS < deadline )); do
        if response=$(printf 'GET /v1/models HTTP/1.0\r\nHost: localhost\r\nAuthorization: Bearer b9r-invalid-probe\r\n\r\n' |
            proxy_engine 3s container exec --interactive "$1" socat -T 2 - UNIX-CONNECT:/relay/llm.sock 2>/dev/null); then
            IFS= read -r status <<<"$response"
            if [[ $status == HTTP/*" 401 "* ]]; then return 0; fi
            if [[ $status == HTTP/*" 200 "* ]]; then break; fi
        fi
        sleep 1
    done
    proxy_error 'the relay upstream did not reject an invalid client key; localhost listener was not started'
}

# No arguments. Adds the local inference API without replacing CLIProxyAPI or its data.
loopback_ensure() {
    local status loopback_image= loopback_role_id=
    if loopback_local_docker; then status=0; else status=$?; fi
    case "$status" in
        0) ;;
        1) printf 'b9r: localhost API is available only on the local system Docker daemon.\n' >&2; return 0 ;;
        *) proxy_error 'could not inspect the Docker endpoint for localhost API'; return ;;
    esac
    loopback_socket_volume &&
        loopback_ensure_role backend &&
        loopback_require_auth "$loopback_role_id" &&
        loopback_ensure_role frontend || return
    # Test the listener and upstream together, without reading or passing credentials.
    if ! timeout --foreground --kill-after=2s 15s bash -c '
        while :; do
            if (
                exec 3<>/dev/tcp/127.0.0.1/8317
                printf "GET /v1/models HTTP/1.0\r\nHost: localhost\r\n\r\n" >&3
                IFS= read -r -t 2 -u 3 status
                [[ $status == HTTP/*" 401 "* ]]
            ) 2>/dev/null; then exit 0; fi
            sleep 1
        done
    '; then
        proxy_error 'localhost API did not answer with the expected authentication challenge'
        return
    fi
    printf 'LLM API: http://127.0.0.1:8317/v1/\n'
}
