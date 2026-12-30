#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
trap 'printf "LLM proxy fixture failed on line %s\n" "$LINENO" >&2' ERR
export STATE="$scratch/state" CALLS="$scratch/calls" PATH="$scratch/bin:$PATH" B9R_ROOT="$scratch"
export PROXY_LOCK_DIR="$scratch/proxies/cliproxyapi"
export ID=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
export RELAY_ID=ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff
export OAUTH_ID=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
export B9R_ENGINE=docker
unset DOCKER_HOST DOCKER_CONTEXT
mkdir -p "$scratch/bin" "$STATE"
cp -a "$root/b9r" "$root/lib" "$root/modules" "$root/proxies" "$root/hooks" "$scratch/"
cli="$scratch/b9r"
test "$("$cli" llm-proxy --complete 1 '')" = $'setup\nstatus\npublish\nunpublish\nlogin\nexec'
test "$("$cli" llm-proxy --complete 2 login '')" = $'codex\nclaude\nantigravity'
test -z "$("$cli" llm-proxy --complete 2 management '')"
test "$("$cli" llm-proxy --complete 2 setup '')" = --publish
test "$("$cli" llm-proxy --complete 3 setup --publish '')" = none
test -z "$("$cli" llm-proxy --complete 3 exec -- '')"
test ! -s "$CALLS"

cat >"$scratch/bin/docker" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "${0##*/}: $*" >>"$CALLS"
for fd in /proc/$$/fd/*; do
    if [[ $fd -ef $PROXY_LOCK_DIR ]]; then
        printf 'engine inherited the proxy operation lock\n' >&2
        exit 97
    fi
done
if [[ $1 == --host ]]; then
    [[ $2 == unix:///var/run/docker.sock && ! ${DOCKER_CONTEXT+x} && ! ${DOCKER_HOST+x} ]]
    shift 2
fi
if [[ $1 == compose ]]; then
    shift
    if [[ $1 == version ]]; then printf 'v2.33.1\n'; exit; fi
    project=
    while [[ $# -gt 0 ]]; do
        case $1 in
            --project-name) project=$2; shift 2 ;;
            --project-directory|--file|--env-file) shift 2 ;;
            *) break ;;
        esac
    done
    if [[ $project == b9r-oauth-* ]]; then
        [[ $B9R_OAUTH_PORT == 1455 || $B9R_OAUTH_PORT == 54545 || $B9R_OAUTH_PORT == 51121 ]]
        case "$1" in
            up)
                [[ ${*: -1} == callback ]]
                printf '%s\n' "$B9R_OAUTH_PORT" >"$STATE/oauth-relay"
                if [[ ${MOCK_OAUTH_PORT_BUSY-} == yes ]]; then
                    printf 'fixture port already in use\n' >&2
                    exit 43
                fi ;;
            ps) [[ $* == 'ps --quiet callback' && -s $STATE/oauth-relay ]]; printf '%s\n' "$RELAY_ID" ;;
            down) [[ $* == down ]]; rm -- "$STATE/oauth-relay" ;;
            *) exit 99 ;;
        esac
        exit
    fi
    case $1 in
        config) exit 0 ;;
        up)
            if [[ $project == b9r-proxy-llm-relay ]]; then
                [[ ${RELAY_PORT_BUSY:-0} != 1 && ${RELAY_PORT_BUSY_ON:-} != ${B9R_RELAY_BIND-} ]] || {
                    printf 'created\n' >"$STATE/relay"
                    printf 'none\n' >"$STATE/relay-health"
                    printf '%s -> 8317/tcp\n' "$B9R_RELAY_BIND" >"$STATE/relay-ports"
                    echo 'fixture port already in use' >&2
                    exit 43
                }
                printf 'running\n' >"$STATE/relay"
                if [[ ${RELAY_UNHEALTHY:-0} == 1 ]]; then printf 'unhealthy\n' >"$STATE/relay-health"; else printf 'healthy\n' >"$STATE/relay-health"; fi
                printf '%s -> 8317/tcp\n' "$B9R_RELAY_BIND" >"$STATE/relay-ports"
                [[ ${RELAY_UNHEALTHY:-0} != 1 ]] || exit 1
                exit 0
            fi
            [[ $project == b9r-proxy-llm ]] || exit 99
            if [[ ${MOCK_COMPOSE_UP_RC:-0} != 0 ]]; then
                printf 'exited\n' >"$STATE/container"
                printf 'sha256:%s\n' "${TARGET_IMAGE_ID:-$ID}" >"$STATE/service-image"
                exit "$MOCK_COMPOSE_UP_RC"
            fi
            printf 'running\n' >"$STATE/container"
            if [[ ${UNREADY:-0} == 1 ]]; then printf 'unhealthy\n' >"$STATE/container-health"; else printf 'healthy\n' >"$STATE/container-health"; fi
            printf 'sha256:%s\n' "${TARGET_IMAGE_ID:-$ID}" >"$STATE/service-image"
            [[ ${UNREADY:-0} != 1 ]] || exit 1
            exit 0 ;;
        pull) [[ $project == b9r-proxy-llm ]] || exit 99; : >"$STATE/compose-pulled"; exit 0 ;;
        down) rm -f "$STATE/relay" "$STATE/relay-health" "$STATE/relay-ports"; exit 0 ;;
        *) exit 99 ;;
    esac
fi
case "$1/$2" in
    compose/*) exit 99 ;;
    info/--format) [[ $3 == '{{.ServerVersion}}' ]]; printf '%s\n' "${MOCK_DOCKER_VERSION:-29.1.3}" ;;
    context/inspect) printf '%s\n' "${ENDPOINT:-unix:///var/run/docker.sock}" ;;
    network/inspect)
        if [[ $4 == *'{{if and'* ]]; then
            [[ $5 == b9r-workspaces && $6 == b9r-internet-bridge ]]
            printf '%s\n' "$ID" "$ID"
        elif [[ ${*: -1} == b9r-internet-bridge ]]; then printf '%s local bridge false egress\n' "$ID"
        else printf '%s b9r-workspaces local bridge true false workspace true false isolated\n' "$ID"; fi ;;
    volume/inspect) [[ -d $STATE/data ]]; printf '%s\n' "${VOLUME_OWNER:-cliproxyapi}" ;;
    volume/ls) if [[ -d $STATE/data ]]; then printf 'b9r-proxy-llm-data\n'; fi ;;
    volume/create) mkdir "$STATE/data" ;;
    image/inspect)
        [[ ${NO_TARGET_IMAGE:-0} != 1 || -e $STATE/compose-pulled ]]
        printf 'sha256:%s\n' "${TARGET_IMAGE_ID:-$ID}" ;;
    container/ls)
        if [[ ${DENIED:-0} == 1 ]]; then echo 'fixture daemon denied' >&2; exit 42; fi
        if [[ $* == *'label=com.docker.compose.project=b9r-proxy-llm-relay'* ]]; then
            if [[ -e $STATE/relay ]]; then printf '%s\n' "$RELAY_ID"; fi
        elif [[ $* == *'label=dev.baibysitter.oauth-login=b9r-oauth-'* ]]; then
            if [[ -e $STATE/oauth-guest ]]; then printf '%s\n' "$OAUTH_ID"; fi
        elif [[ $* == *'label=dev.baibysitter.managed=true'* ]]; then
            if [[ -n ${WORKSPACE_NAME-} ]]; then printf '%s\n' "$WORKSPACE_NAME"; fi
        else
            if [[ -e $STATE/container ]]; then printf 'b9r-proxy-llm\n'; fi
            if [[ -n ${STALE_NAME-} ]]; then printf '%s\n' "$STALE_NAME"; fi
        fi ;;
    container/inspect)
        if [[ ${5-} == "$RELAY_ID" ]]; then
            case "$4" in
                *'dev.baibysitter.proxy-relay'*)
                    if [[ $4 == *'.State.Status'* ]]; then
                        health=none
                        [[ ${RELAY_NO_HEALTH:-0} == 1 ]] || health=$(<"$STATE/relay-health")
                        printf '%s %s %s %s\n' "$RELAY_ID" "$(<"$STATE/relay")" "$health" "${RELAY_OWNER:-cliproxyapi}"
                    else printf 'cliproxyapi\n'; fi ;;
                *'.PortBindings'*|*'.NetworkSettings.Ports'*)
                    if [[ -s $STATE/oauth-relay ]]; then printf '%s -> 18318/tcp\n' "${MOCK_OAUTH_BIND:-127.0.0.1:$(<"$STATE/oauth-relay")}";
                    else cat "$STATE/relay-ports"; fi ;;
                *) exit 99 ;;
            esac
            exit
        fi
        [[ -e $STATE/container ]]
        case "$4" in
            *'dev.baibysitter.shell-user'*)
                printf '%s /%s runc true true fixture:1000:1000 %s\n' "$WORKSPACE_ID" "$WORKSPACE_NAME" "$ID" ;;
            *'com.docker.compose.project'*)
                if [[ $4 == *'.State.Status'* ]]; then
                    [[ $5 == b9r-proxy-llm && ${BAD_INSPECT:-0} != 1 ]]
                    health=none
                    [[ ! -s $STATE/container-health ]] || health=$(<"$STATE/container-health")
                    [[ -z ${CONTAINER_HEALTH-} ]] || health=$CONTAINER_HEALTH
                    [[ ${UNREADY:-0} != 1 ]] || health=unhealthy
                    project=${COMPOSE_PROJECT:-b9r-proxy-llm}
                    service=${COMPOSE_SERVICE:-cliproxyapi}
                    printf '%s %s %s %s %s %s\n' "$ID" "$(<"$STATE/container")" "${OWNER:-cliproxyapi}" \
                        "$project" "$service" "$health"
                else
                    printf '%s %s %s\n' "${OWNER:-cliproxyapi}" "${COMPOSE_PROJECT-}" "${COMPOSE_SERVICE-}"
                fi ;;
            *'.State.Status'*) [[ $5 == b9r-proxy-llm && ${BAD_INSPECT:-0} != 1 ]]
                printf '%s %s %s\n' "$ID" "$(<"$STATE/container")" "${OWNER:-cliproxyapi}" ;;
            *'.PortBindings'*|*'.NetworkSettings.Ports'*) [[ $5 == "$ID" ]]; cat "$STATE/ports" ;;
            *'.Mounts'*) [[ $5 == "$ID" ]]; printf 'volume %s /data true\n' "${MOCK_VOLUME:-b9r-proxy-llm-data}" ;;
            *'.Config.Entrypoint'*) printf '["/CLIProxyAPI/CLIProxyAPI"]\n["--config","/data/config.yaml"]\n' ;;
            *'.Path'*) printf '/CLIProxyAPI/CLIProxyAPI\n["--config","%s"]\n%s\nMANAGEMENT_PASSWORD=%s\n' \
                "${CONFIG_PATH:-/data/config.yaml}" "${NETWORK_MODE:-bridge}" "${ENV_PASSWORD-}" ;;
            '{{.Image}}')
                if [[ -n ${IMAGE_ID-} ]]; then printf 'sha256:%s\n' "$IMAGE_ID"
                elif [[ -s $STATE/service-image ]]; then cat "$STATE/service-image"
                else printf 'sha256:%s\n' "$ID"; fi ;;
            *'.NetworkSettings.Networks'*) printf 'b9r-internet-bridge %s\nb9r-workspaces %s\n' "$ID" "$ID" ;;
            *) exit 99 ;;
        esac ;;
    container/diff) ;;
    container/create)
        shift 2
        [[ $* == '--pull=never --interactive --tty --name b9r-oauth-'*' --label dev.baibysitter.oauth-login=b9r-oauth-'* ]]
        [[ $* == *" --log-driver none --network container:$RELAY_ID --mount type=volume,source=b9r-proxy-llm-data,target=/data,volume-nocopy --entrypoint /CLIProxyAPI/CLIProxyAPI sha256:$ID --config /data/config.yaml --"*'-login --no-browser' ]]
        printf '%s\n' "$*" >"$STATE/oauth-argv"
        touch "$STATE/oauth-guest"
        if [[ ${MOCK_OAUTH_CREATE_LOST_ID-} == yes ]]; then exit 45; fi
        printf '%s\n' "$OAUTH_ID" ;;
    container/start)
        [[ $* == "container start --attach --interactive $OAUTH_ID" && -e $STATE/oauth-guest && -t 0 ]]
        if flock -n "$PROXY_LOCK_DIR" true; then printf 'OAuth login lost the proxy lock\n' >&2; exit 98; fi
        printf 'fixture native login output\n'
        if [[ ${MOCK_OAUTH_WAIT-} == yes ]]; then
            touch "$STATE/oauth-waiting"
            for _ in {1..100}; do
                [[ -e $STATE/oauth-guest ]] || exit 137
                sleep 0.1
            done
            exit 99
        fi
        exit "${MOCK_OAUTH_EXIT:-0}" ;;
    container/run)
        if [[ $* == *'--entrypoint /bin/bash'* ]]; then
            script=${*: -1}
            script=${script//\/data/$STATE/data}
            case "$script" in
                *$'\nmanagement_snapshot') /bin/bash -c "$script" ;;
                *$'\nmanagement_replace') /bin/bash -c "$script" ;;
                *) [[ $* == *'--rm --interactive --network none --mount type=volume,source=b9r-proxy-llm-data,target=/data'* ]] || exit 99
                   [[ ${FAIL_SEED:-0} != 1 ]]
                   /bin/bash -ec "$script" ;;
            esac
            exit
        fi
        [[ $* == *'--rm --interactive --network none --mount type=volume,source=b9r-proxy-llm-data,target=/data'* && $* != *--publish* ]]
        [[ ${FAIL_SEED:-0} != 1 ]]
        script=${*: -1}
        /bin/bash -ec "${script//\/data/$STATE/data}" ;;
    container/rm)
        if [[ ${4-} == "$OAUTH_ID" && -e $STATE/oauth-guest ]]; then
            rm -- "$STATE/oauth-guest"
        elif [[ ${4-} == "$RELAY_ID" && -e $STATE/relay ]]; then
            rm -f "$STATE/relay" "$STATE/relay-health" "$STATE/relay-ports"
        else
            exit 99
        fi ;;
    container/exec)
        [[ $(<"$STATE/container") == running ]]
        if [[ ${*: -1} == *$'\nmanagement_snapshot' ]]; then
            script=${*: -1}
            /bin/bash -c "${script//\/data/$STATE/data}"
            exit
        fi
        if [[ ${*: -1} == *$'\nworkspace_apply' ]]; then
            script=${*: -1}
            script=${script%$'\nworkspace_apply'}
            script=${script//\/data/$STATE/data}
            if [[ ${CONCURRENT_EDIT:-0} == 1 ]]; then echo '# concurrent edit' >>"$STATE/data/config.yaml"; fi
            /bin/bash -c "$script"'
                sleep() { :; }
                workspace_inference_status() {
                    [[ ${FAIL_KEY_RELOAD:-0} != 1 ]] || return 1
                    if [[ -n $1 ]] && grep -Fq -- "$1" "$config"; then echo 200; else echo 401; fi
                }
                workspace_apply
            '
            exit
        fi
        if [[ $* == *'b9r-key 1000:1000' ]]; then
            test "$5" = 0 && test "$6" = "$WORKSPACE_ID"
            cat >"$STATE/guest-key"
            exit
        fi
        if [[ $3 == --interactive ]]; then
            if flock -n "$PROXY_LOCK_DIR" true; then
                printf 'proxy operation lock is not held during exec\n' >&2
                exit 98
            fi
            shift 3
            if [[ $1 == "$ID" && $2 == /bin/bash && $3 == -c ]]; then
                cat >"$STATE/model-query-key"
                if [[ ${MOCK_EMPTY_MODELS:-0} == 1 ]]; then
                    body='{"data":[]}'
                else
                    body='{"data":[{"id":"claude-fixture","owned_by":"anthropic"},{"id":"gpt-fixture","owned_by":"openai"}]}'
                fi
                printf 'HTTP/1.0 200 OK\r\nContent-Length: %s\r\n\r\n%s' "${#body}" "$body"
                exit
            fi
            if [[ ${MOCK_TTY:-no} == yes ]]; then
                [[ $1 == --tty && -t 0 && -t 1 && -t 2 ]]
                shift
            fi
            [[ $1 == "$ID" && $2 == /CLIProxyAPI/CLIProxyAPI ]]
            shift 2
            printf '%s\0' "$@" >"$STATE/exec-args"
            if [[ ${MOCK_INPUT:-no} == yes ]]; then cat >"$STATE/exec-input"; fi
            printf 'upstream stdout\n'
            printf 'upstream stderr\n' >&2
            exit "${MOCK_EXEC_RC:-0}"
        fi
        [[ $3 == "$ID" && $4 == timeout && ${UNREADY:-0} != 1 ]]
        [[ $* == *'/dev/tcp/127.0.0.1/8317'* ]] ;;
    *) exit 99 ;;
esac
STUB
chmod +x "$scratch/bin/docker"

# Args: expected exit code, command and arguments. Output saved for assertions.
expect() {
    local expected=$1 status=0
    shift
    "$@" >"$scratch/out" 2>"$scratch/err" || status=$?
    if [[ $expected != "$status" ]]; then
        printf 'Expected %s, got %s: %s\n' "$expected" "$status" "$*" >&2
        cat "$scratch/out" "$scratch/err" >&2
        cat "$CALLS" >&2
        return 1
    fi
}

"$cli" llm-proxy help | grep -Fq 'llm-proxy setup'
test -z "$("$cli" llm-proxy --list)"
for invalid in '' localhost:8317 :8317 127.0.0.1:0 127.0.0.1:65536 256.0.0.1:8317 127.00.0.1:8317 127.0.0.1:7/udp '[::1]:8317'; do
    expect 2 "$cli" llm-proxy setup --publish "$invalid"
    expect 2 "$cli" llm-proxy publish "$invalid"
done
expect 2 "$cli" llm-proxy setup --publish
expect 2 "$cli" llm-proxy status --publish none
expect 2 "$cli" llm-proxy publish none
expect 2 "$cli" llm-proxy unpublish none
expect 2 "$cli" llm-proxy exec
expect 2 "$cli" llm-proxy exec --
expect 2 "$cli" llm-proxy login
expect 2 "$cli" llm-proxy login --codex-login
expect 2 "$cli" llm-proxy login claude --no-browser
expect 2 "$cli" llm-proxy management enable extra
expect 2 "$cli" llm-proxy management disable
expect 2 "$cli" llm-proxy management enable
expect 2 env B9R_ENGINE=podman "$cli" llm-proxy status
grep -Fq 'unsupported engine Podman' "$scratch/err"
expect 2 env B9R_ROOT="$scratch" bash "$scratch/proxies/cliproxyapi/proxy.sh" status other
grep -Fq 'unsupported engine other' "$scratch/err"
test ! -e "$CALLS"

expect 0 "$cli" llm-proxy status
grep -Fq 'unconfigured (optional)' "$scratch/out"
expect 0 env B9R_ROOT="$scratch" "$scratch/hooks/update/10-llm-proxy"
if grep -Eq 'image |container (create|start|stop)|volume' "$CALLS"; then exit 1; fi
expect 42 env DENIED=1 "$cli" llm-proxy status
grep -Fxq 'fixture daemon denied' "$scratch/err"
if grep -Eq 'container (create|start|exec|run)|volume' "$CALLS"; then exit 1; fi

# Fresh bind choices on each kind of connection. Exact port maps exclude callback publication.
fresh_bind() {
    local expected=$1 actual=
    shift
    rm -rf -- "$STATE"
    mkdir "$STATE"
    expect 0 "$@"
    [[ ! -f $STATE/relay-ports ]] || actual=$(<"$STATE/relay-ports")
    test "$actual" = "$expected"
    test ! -s "$STATE/ports"
}
# CLIProxyAPI inference setup must work with PyYAML alone.
mkdir "$scratch/block-bcrypt"
printf 'raise ImportError("fixture: bcrypt deliberately blocked")\n' >"$scratch/block-bcrypt/bcrypt.py"
: >"$CALLS"
fresh_bind '127.0.0.1:8317 -> 8317/tcp' env PYTHONPATH="$scratch/block-bcrypt" "$cli" llm-proxy setup
test "$(grep -Fc 'context inspect' "$CALLS")" = 1
grep -Fq 'docker: --host unix:///var/run/docker.sock network inspect ' "$CALLS"
: >"$CALLS"
expect 1 "$cli" llm-proxy setup --publish 0.0.0.0:8317
grep -Fq 'conflicts with existing bindings' "$scratch/err"
test "$(<"$STATE/relay-ports")" = '127.0.0.1:8317 -> 8317/tcp'
if grep -Eq 'container (create|start|stop|rename)|volume' "$CALLS"; then exit 1; fi
test "$(<"$STATE/container")" = running
: >"$CALLS"
expect 0 "$cli" llm-proxy publish 127.0.0.1:18317
test "$(<"$STATE/relay-ports")" = '127.0.0.1:18317 -> 8317/tcp'
test "$(<"$STATE/container")" = running
if grep -Eq 'container (create|start|stop|rename|rm)' "$CALLS"; then exit 1; fi
printf 'exited\n' >"$STATE/relay"
: >"$CALLS"
expect 0 "$cli" llm-proxy publish 127.0.0.1:18317
test "$(<"$STATE/relay")" = running
: >"$CALLS"
expect 43 env RELAY_PORT_BUSY_ON=127.0.0.1:18318 "$cli" llm-proxy publish 127.0.0.1:18318
! grep -Fq 'restored' "$scratch/err"
test "$(grep -c 'compose .* up' "$CALLS")" -eq 1
test "$(<"$STATE/relay-ports")" = '127.0.0.1:18318 -> 8317/tcp'
test "$(<"$STATE/container")" = running
expect 0 "$cli" llm-proxy unpublish
test ! -e "$STATE/relay"
test "$(<"$STATE/container")" = running
fresh_bind '127.0.0.1:1455 -> 8317/tcp' "$cli" llm-proxy setup --publish 127.0.0.1:1455
expect 0 "$cli" llm-proxy publish 127.0.0.1:1455
grep -Fq 'already has the requested binding' "$scratch/out"
: >"$CALLS"
expect 0 env B9R_ROOT="$scratch" "$scratch/hooks/update/10-llm-proxy"
expect 0 env IMAGE_ID=older-image "$cli" llm-proxy status
grep -Fq 'image is outdated' "$scratch/out"
expect 0 env NO_TARGET_IMAGE=1 "$cli" llm-proxy status
grep -Fq 'not available locally' "$scratch/out"
if grep -Eq 'compose .* pull|container (create|start|stop|rename|rm)|volume create|network create' "$CALLS"; then exit 1; fi
printf 'sha256:old-image\n' >"$STATE/service-image"
: >"$CALLS"
expect 1 env COMPOSE_PROJECT=- COMPOSE_SERVICE=- "$cli" llm-proxy setup
grep -Fq 'not managed by Compose; remove it and rerun setup' "$scratch/err"
test "$(<"$STATE/container")" = running
if grep -Eq 'compose .* up|container rm --force' "$CALLS"; then exit 1; fi
expect 0 "$cli" llm-proxy status
grep -Fq 'is running (port 8317 ready)' "$scratch/out"
fresh_bind '192.0.2.1:18317 -> 8317/tcp' "$cli" llm-proxy setup --publish 192.0.2.1:18317
expect 0 "$cli" llm-proxy publish 192.0.2.1:18317
grep -Fq 'already has the requested binding' "$scratch/out"
fresh_bind '' "$cli" llm-proxy setup --publish none
fresh_bind '' env ENDPOINT=ssh://fixture "$cli" llm-proxy setup
fresh_bind '' env DOCKER_HOST=tcp://fixture:2376 "$cli" llm-proxy setup
fresh_bind '' env DOCKER_HOST=tcp://fixture:2376 DOCKER_CONTEXT=default "$cli" llm-proxy setup
# Unsupported explicit binds fail before touching a network or volume.
rm -rf -- "$STATE"
mkdir "$STATE"
: >"$CALLS"
expect 2 env B9R_ENGINE=podman "$cli" llm-proxy setup --publish 127.0.0.1:8317
expect 1 env ENDPOINT=ssh://fixture "$cli" llm-proxy setup --publish 127.0.0.1:8317
expect 1 env DOCKER_HOST=tcp://fixture:2376 "$cli" llm-proxy setup --publish 127.0.0.1:8317
if grep -Eq 'container (create|start|run)|volume|network' "$CALLS"; then exit 1; fi

# A seed failure leaves an owned volume, not a half-initialized container.
expect 1 env FAIL_SEED=1 "$cli" llm-proxy setup
grep -Fq 'no service container was started' "$scratch/err"
test -d "$STATE/data"
test ! -e "$STATE/container"
expect 1 env VOLUME_OWNER=foreign "$cli" llm-proxy setup
grep -Fq 'volume b9r-proxy-llm-data is already in use' "$scratch/err"
test ! -e "$STATE/data/config.yaml"

# A Compose service start failure is propagated. Setup can retry the stopped service.
expect 43 env MOCK_COMPOSE_UP_RC=43 "$cli" llm-proxy setup
grep -Fq 'Compose service did not become healthy' "$scratch/err"
config="$STATE/data/config.yaml"
grep -Fxq '  allow-remote: false' "$config"
grep -Fxq '  secret-key: ""' "$config"
grep -Fxq '  disable-control-panel: true' "$config"
grep -Eq '^    - "[0-9a-f]{64}"$' "$config"
test "$(stat -c %a "$config")" = 600
# Model operator data and an existing non-default binding, including a legacy setting.
printf '  # synthetic operator config\n' >>"$config"
sed -i '/^server:/a\  server-id: 94c0ef8f-0c71-4742-ba42-026ccfd75cd4' "$config"
printf 'synthetic sign-in sentinel\n' >"$STATE/data/auth/test"
cp "$config" "$scratch/saved-config"
printf 'running\n' >"$STATE/relay"
printf 'healthy\n' >"$STATE/relay-health"
printf '0.0.0.0:8317 -> 8317/tcp\n' >"$STATE/relay-ports"
: >"$CALLS"
expect 1 "$cli" llm-proxy status
grep -Fq 'Compose service is exited' "$scratch/err"
grep -Fxq '0.0.0.0:8317 -> 8317/tcp' "$scratch/out"
expect 1 env BAD_INSPECT=1 "$cli" llm-proxy status
grep -Fq 'could not inspect the existing container' "$scratch/err"
expect 1 env OWNER=foreign "$cli" llm-proxy setup
grep -Fq 'the container name is already in use' "$scratch/err"
expect 1 env COMPOSE_PROJECT=legacy "$cli" llm-proxy status
grep -Fq 'service container is not managed by Compose' "$scratch/err"
for bind in none 127.0.0.1:8317; do
    expect 1 "$cli" llm-proxy setup --publish "$bind"
    grep -Fq 'conflicts with existing bindings' "$scratch/err"
done
if grep -Eq 'container (create|start|exec|run|rm)|volume|network' "$CALLS"; then exit 1; fi
expect 0 "$cli" llm-proxy setup --publish 0.0.0.0:8317
expect 0 "$cli" llm-proxy setup
expect 0 "$cli" llm-proxy status
grep -Fxq '0.0.0.0:8317 -> 8317/tcp' "$scratch/out"
printf 'unhealthy\n' >"$STATE/relay-health"
expect 1 "$cli" llm-proxy status
grep -Fq 'the host relay is not healthy' "$scratch/err"
printf 'healthy\n' >"$STATE/relay-health"
expect 1 env RELAY_NO_HEALTH=1 "$cli" llm-proxy status
grep -Fq 'the host relay is not healthy' "$scratch/err"
expect 1 env UNREADY=1 "$cli" llm-proxy status
grep -Fq 'Compose health is unhealthy' "$scratch/err"
cp -p "$config" "$scratch/before-unready-setup"
expect 1 env UNREADY=1 "$cli" llm-proxy setup
grep -Fq 'Compose service did not become healthy' "$scratch/err"
cmp "$scratch/before-unready-setup" "$config"
test ! -e "$STATE/data/.b9r-management"
test "$(grep -c 'compose.* up' "$CALLS")" -ge 1
if grep -Eq 'container (create|rm|restart|logs)|volume (create|rm)|network (create|rm)' "$CALLS"; then exit 1; fi
printf 'healthy\n' >"$STATE/container-health"
: >"$CALLS"
expect 0 "$cli" llm-proxy publish 0.0.0.0:8317
grep -Fq 'already has the requested binding' "$scratch/out"
if grep -Eq 'container (create|start|stop|rename|rm)|volume|network' "$CALLS"; then exit 1; fi

# Existing data is reused even when there is no container (e.g. a failed create).
rm "$STATE/container"
expect 0 "$cli" llm-proxy setup --publish none
cmp "$config" "$scratch/saved-config"
grep -Fxq 'synthetic sign-in sentinel' "$STATE/data/auth/test"
key=$(grep -oE '[a-f0-9]{64}' "$config")
if grep -Fq -- "$key" "$CALLS" "$scratch/out" "$scratch/err"; then exit 1; fi
test ! -e "$scratch/config.sh"

# Rebinds are guarded before mutation.
: >"$CALLS"
expect 0 "$cli" llm-proxy unpublish
grep -Fq 'already has no host publication' "$scratch/out"
expect 2 env B9R_ENGINE=podman "$cli" llm-proxy publish 0.0.0.0:8317
expect 1 env ENDPOINT=ssh://fixture "$cli" llm-proxy publish 0.0.0.0:8317
expect 1 env DOCKER_HOST=tcp://fixture:2376 "$cli" llm-proxy unpublish
expect 2 "$cli" llm-proxy update
printf 'exited\n' >"$STATE/container"
expect 1 "$cli" llm-proxy publish
grep -Fq 'require a running managed proxy' "$scratch/err"
printf 'running\n' >"$STATE/container"
printf 'running\n' >"$STATE/relay"
printf 'healthy\n' >"$STATE/relay-health"
printf '127.0.0.1:8317 -> 8317/tcp\n' >"$STATE/relay-ports"
: >"$CALLS"
expect 0 "$cli" llm-proxy unpublish
test "$(<"$STATE/container")" = running
test ! -e "$STATE/relay"
if grep -Eq 'container (create|start|stop|rename)|volume' "$CALLS"; then exit 1; fi

# Proxy exec passes exact arguments (including new provider flags), streams and status.
printf 'running\n' >"$STATE/container"
: >"$CALLS"
for override in OWNER=foreign MOCK_VOLUME=foreign VOLUME_OWNER=foreign; do
    expect 1 env "$override" "$cli" llm-proxy exec --help
done
printf 'exited\n' >"$STATE/container"
expect 1 "$cli" llm-proxy exec --help
grep -Fq 'exec requires a running managed proxy' "$scratch/err"
if grep -Eq 'container (create|start|exec|stop|rename|rm)|volume create' "$CALLS"; then exit 1; fi

printf 'running\n' >"$STATE/container"
args=(--future-provider-login --config '/data/provider config.yaml' '--example=a;b' '*' '--' '')
printf '%s\0' --config /data/config.yaml "${args[@]}" >"$scratch/expected-args"
printf 'synthetic input\n' >"$scratch/input"
expect 43 env MOCK_EXEC_RC=43 MOCK_INPUT=yes "$cli" llm-proxy exec -- "${args[@]}" <"$scratch/input"
cmp "$scratch/expected-args" "$STATE/exec-args"
cmp "$scratch/input" "$STATE/exec-input"
grep -Fxq 'upstream stdout' "$scratch/out"
grep -Fxq 'upstream stderr' "$scratch/err"

# A positional word is still passed to the fixed binary, never executed as a shell.
expect 0 "$cli" llm-proxy exec /bin/sh -c 'echo not a shell command'
cmp <(printf '%s\0' --config /data/config.yaml /bin/sh -c 'echo not a shell command') "$STATE/exec-args"
grep -Fq 'docker: container exec --interactive ' "$CALLS"
export TEST_CLI="$cli"
MOCK_TTY=yes script -qefc '"$TEST_CLI" llm-proxy exec --claude-login --no-browser' /dev/null \
    </dev/null >"$scratch/tty-output"
cmp <(printf '%s\0' --config /data/config.yaml --claude-login --no-browser) "$STATE/exec-args"
grep -Fq 'docker: container exec --interactive --tty ' "$CALLS"
if grep -Eq 'container (create|start|stop|rename|rm)|volume create|network ' "$CALLS"; then exit 1; fi

# Browser-only OAuth uses a distinct loopback relay and one login guest; bare
# exec above still never prepares a guest or publishes a callback.
printf 'healthy\n' >"$STATE/container-health"
cp -- "$config" "$scratch/before-oauth"
: >"$CALLS"
expect 1 "$cli" llm-proxy login codex </dev/null
grep -Fq 'requires an interactive terminal' "$scratch/err"
test ! -s "$CALLS"
export TEST_PROVIDER=codex
login_cli='exec "$TEST_CLI" llm-proxy login "$TEST_PROVIDER"'
for override in ENDPOINT=ssh://fixture OWNER=foreign VOLUME_OWNER=foreign CONTAINER_HEALTH=unhealthy MOCK_DOCKER_VERSION=27.5.1 IMAGE_ID="$RELAY_ID"; do
    expect 1 env "$override" script -qefc "$login_cli" /dev/null </dev/null
    test ! -e "$STATE/oauth-relay"
done
for provider in codex:1455 claude:54545 antigravity:51121; do
    TEST_PROVIDER=${provider%:*}
    expect 0 script -qefc "$login_cli" /dev/null </dev/null
    grep -Fq "Callback: 127.0.0.1:${provider#*:}" "$scratch/out"
    grep -Fq 'fixture native login output' "$scratch/out"
    grep -Fq -- "--$TEST_PROVIDER-login --no-browser" "$STATE/oauth-argv"
    test ! -e "$STATE/oauth-guest"
    test ! -e "$STATE/oauth-relay"
done
expect 43 env MOCK_OAUTH_PORT_BUSY=yes script -qefc "$login_cli" /dev/null </dev/null
grep -Fq 'check whether the port is in use' "$scratch/out"
test ! -e "$STATE/oauth-relay"
expect 1 env MOCK_OAUTH_BIND=0.0.0.0:51121 script -qefc "$login_cli" /dev/null </dev/null
grep -Fq 'unexpected OAuth relay mapping' "$scratch/out"
test ! -e "$STATE/oauth-relay"
expect 45 env MOCK_OAUTH_CREATE_LOST_ID=yes script -qefc "$login_cli" /dev/null </dev/null
test ! -e "$STATE/oauth-relay"
test ! -e "$STATE/oauth-guest"
expect 44 env MOCK_OAUTH_EXIT=44 script -qefc "$login_cli" /dev/null </dev/null
test ! -e "$STATE/oauth-relay"
test ! -e "$STATE/oauth-guest"

# An interrupted login removes both resources without touching inference.
export MOCK_OAUTH_WAIT=yes
script -qefc 'printf "%s\n" "$$" >"$STATE/oauth-pid"; exec "$TEST_CLI" llm-proxy login codex' /dev/null \
    </dev/null >"$scratch/oauth-cancel" &
pty=$!
for _ in {1..100}; do [[ ! -e $STATE/oauth-waiting ]] || break; sleep 0.1; done
test -e "$STATE/oauth-waiting"
kill -TERM "$(<"$STATE/oauth-pid")"
status=0
wait "$pty" || status=$?
unset MOCK_OAUTH_WAIT
test "$status" = 143
test ! -e "$STATE/oauth-relay"
test ! -e "$STATE/oauth-guest"
test "$(<"$STATE/container")" = running
cmp "$config" "$scratch/before-oauth"

# Setup is the only management-password entry point; no explicit management command remains.
test -z "$("$cli" llm-proxy --complete 2 management '')"
expect 2 "$cli" llm-proxy management enable
expect 0 "$cli" llm-proxy help
if grep -Fq 'llm-proxy management' "$scratch/out"; then exit 1; fi

# Setup's password controls exactly the three management config scalars and preserves the rest.
cp -p "$config" "$scratch/before-management"
first='fixture # first " b9r \ path'
second='fixture second ! b9r'
drive=(python3 "$root/tests/management-tty.py")
setup=("$cli" llm-proxy setup)
expect 0 "${drive[@]}" "${setup[@]}" <<<"$first"
grep -Fq 'Management password (empty to disable): ' "$scratch/out"
grep -Fq 'Anthropic / Claude Messages: http://b9r-proxy-llm:8317/v1/messages' "$scratch/out"
grep -Fq 'OpenAI-compatible / Codex: http://b9r-proxy-llm:8317/v1' "$scratch/out"
grep -Fq 'claude-fixture' "$scratch/out"
grep -Fq 'gpt-fixture' "$scratch/out"
python3 - "$config" "$first" <<'PY'
import sys, yaml
from pathlib import Path
c = yaml.safe_load(Path(sys.argv[1]).read_text())
assert c['management'] == {'allow-remote': True, 'secret-key': sys.argv[2], 'disable-control-panel': False}
PY
if grep -Fq -- "$first" "$scratch/out" "$scratch/err" "$CALLS"; then exit 1; fi
cmp <(grep -vE '^  (allow-remote|secret-key|disable-control-panel):' "$scratch/before-management") \
    <(grep -vE '^  (allow-remote|secret-key|disable-control-panel):' "$config")
expect 0 "${drive[@]}" env SHELLOPTS=allexport:xtrace "$cli" llm-proxy setup <<<"y
$second"
grep -Fq 'Management password is already set. Change it? [y/N]: ' "$scratch/out"
grep -Fq 'Management password (empty to disable): ' "$scratch/out"
python3 - "$config" "$second" <<'PY'
import sys, yaml
from pathlib import Path
assert yaml.safe_load(Path(sys.argv[1]).read_text())['management']['secret-key'] == sys.argv[2]
PY
if grep -Fq -- "$second" "$scratch/out" "$scratch/err" "$CALLS"; then exit 1; fi

# Declining a rotation preserves the existing password and setup still starts the service.
cp -p "$config" "$scratch/enabled-management"
expect 0 "${drive[@]}" "${setup[@]}" <<<"n"
grep -Fq 'Management password is already set. Change it? [y/N]: ' "$scratch/out"
cmp "$scratch/enabled-management" "$config"
test "$(<"$STATE/container")" = running

# A selected rotation with an empty password disables management.
expect 0 "${drive[@]}" "${setup[@]}" <<<"y
"
grep -Fq 'Management password (empty to disable): ' "$scratch/out"
python3 - "$config" <<'PY'
import sys, yaml
from pathlib import Path
m = yaml.safe_load(Path(sys.argv[1]).read_text())['management']
assert m == {'allow-remote': False, 'secret-key': '', 'disable-control-panel': True}
PY
test "$(<"$STATE/container")" = running
expect 0 "${drive[@]}" "${setup[@]}" </dev/null
python3 - "$config" <<'PY'
import sys, yaml
from pathlib import Path
assert yaml.safe_load(Path(sys.argv[1]).read_text())['management']['allow-remote'] is False
PY

# Ctrl-C cancels without changing the proxy config or starting/replacing resources.
cp -p "$config" "$scratch/before-cancel"
: >"$CALLS"
expect 130 "${drive[@]}" "${setup[@]}" < <(printf '\003')
cmp "$scratch/before-cancel" "$config"
if grep -Eq 'volume create|compose .* up|container (create|start|stop|rename|rm)' "$CALLS"; then exit 1; fi

# A failed Compose start leaves the explicitly selected management setting in config.
printf 'exited\n' >"$STATE/container"
expect 43 "${drive[@]}" env MOCK_COMPOSE_UP_RC=43 "$cli" llm-proxy setup <<<"$first"
grep -Fq 'Compose service did not become healthy' "$scratch/out"
python3 - "$config" "$first" <<'PY'
import sys, yaml
from pathlib import Path
assert yaml.safe_load(Path(sys.argv[1]).read_text())['management']['secret-key'] == sys.argv[2]
PY
test "$(<"$STATE/container")" = exited
test ! -e "$STATE/data/.b9r-management"
printf 'running\n' >"$STATE/container"

# Empty/no-TTY setup does not probe management routes or print management warnings.
: >"$CALLS"
expect 0 setsid -w "$cli" llm-proxy setup </dev/null
if grep -Eqi 'management.*(reachable|accessible|warning)|/v0/management/config' "$CALLS" "$scratch/out" "$scratch/err"; then exit 1; fi
expect 0 env MOCK_EMPTY_MODELS=1 setsid -w "$cli" llm-proxy setup </dev/null
grep -Fq 'No provider endpoints or models are configured yet.' "$scratch/out"
grep -Fq 'b9r llm-proxy exec -- --codex-device-login' "$scratch/out"
grep -Fq 'b9r llm-proxy login claude' "$scratch/out"
grep -Fq 'https://github.com/router-for-me/CLIProxyAPI' "$scratch/out"

# An unhealthy Compose service leaves the valid config update in place for retry.
rm -rf -- "$STATE"
mkdir "$STATE"
expect 0 "$cli" llm-proxy setup
sed -i '/^server:/a\  server-id: 94c0ef8f-0c71-4742-ba42-026ccfd75cd4' "$STATE/data/config.yaml"
expect 1 "${drive[@]}" env UNREADY=1 "$cli" llm-proxy setup <<<"$first"
grep -Fq 'Compose service did not become healthy' "$scratch/out" "$scratch/err"
python3 - "$STATE/data/config.yaml" "$first" <<'PY'
import sys, yaml
from pathlib import Path
config = yaml.safe_load(Path(sys.argv[1]).read_text())
assert config['management']['secret-key'] == sys.argv[2]
assert config['server']['server-id'] == '94c0ef8f-0c71-4742-ba42-026ccfd75cd4'
PY
test ! -e "$STATE/data/.b9r-management"
expect 0 "$cli" llm-proxy setup
printf 'synthetic sign-in sentinel\n' >"$STATE/data/auth/test"

# The same transaction serializes key edits, preserves the operator's bytes,
# and does not deliver a credential when the reload could not be verified.
export WORKSPACE_NAME=fixture WORKSPACE_ID=abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789
proxy="$scratch/proxies/cliproxyapi/proxy.sh"
cp -p "$config" "$scratch/before-key"
expect 1 env FAIL_KEY_RELOAD=1 "$cli" llm-proxy setup
cmp "$scratch/before-key" "$config"
test ! -e "$STATE/guest-key"
expect 0 env PYTHONPATH="$scratch/block-bcrypt" "$cli" llm-proxy setup
key=$(<"$STATE/guest-key")
[[ $key =~ ^b9r-ws\.fixture\.$WORKSPACE_ID\.[0-9a-f]{64}$ ]]
expect 0 "$cli" llm-proxy setup
[[ $(<"$STATE/guest-key") == "$key" ]]
test "$(grep -Fc -- "$key" "$config")" = 1
if grep -Fq -- "$key" "$CALLS" "$scratch/out" "$scratch/err"; then exit 1; fi
prior_call_count=$(wc -l <"$CALLS")
expect 0 env B9R_ROOT="$scratch" PYTHONPATH="$scratch/block-bcrypt" NO_TARGET_IMAGE=1 IMAGE_ID=older-image bash "$proxy" revoke docker "$WORKSPACE_ID"
if tail -n "+$((prior_call_count + 1))" "$CALLS" | grep -Eq 'image inspect|container inspect --format \{\{\.Image\}\}'; then
    exit 1
fi
cmp "$scratch/before-key" "$config"
expect 0 env B9R_ROOT="$scratch" bash "$proxy" issue docker "$WORKSPACE_ID"
[[ $(<"$STATE/guest-key") != "$key" ]]
if grep -Fq -- "$key" "$config"; then exit 1; fi
