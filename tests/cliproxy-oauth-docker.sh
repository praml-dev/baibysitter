#!/usr/bin/env bash
# Disposable Docker host only. No browser, accounts or real credentials.
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
source "$root/lib/defaults.sh"
source "$root/lib/engines/docker.sh"
scratch=$(mktemp -d)
project=b9r-oauth-ci-$$
file="$root/proxies/cliproxyapi/compose-oauth.yaml"
volume="$project-data"
workspace="$project-workspaces"
image="$project:fixture"
relay_image=$B9R_DEFAULT_FORWARD_IMAGE
port= guest= pty=

cleanup() {
    local status=$?
    if [[ -n $port ]]; then engine_proxy_oauth_down '' "$file" "$project" "$relay_image" "$port" "$guest" || :; fi
    if [[ -n $pty ]]; then wait "$pty" || :; fi
    if (( status != 0 )) && [[ -f $scratch/terminal ]]; then tail -n 40 "$scratch/terminal" >&2; fi
    docker network rm "$workspace" >/dev/null 2>&1 || :
    docker volume rm "$volume" >/dev/null 2>&1 || :
    docker image rm "$image" >/dev/null 2>&1 || :
    rm -rf -- "$scratch"
}
trap cleanup EXIT
trap 'printf "OAuth Docker fixture failed on line %s\n" "$LINENO" >&2' ERR

docker image inspect "$relay_image" >/dev/null 2>&1 || docker pull "$relay_image"
cat >"$scratch/Dockerfile" <<'DOCKERFILE'
ARG BASE
FROM ${BASE}
COPY --chmod=0755 login /CLIProxyAPI/CLIProxyAPI
COPY --chmod=0755 response /response
DOCKERFILE
cat >"$scratch/login" <<'GUEST'
#!/bin/sh
set -eu
test "$1 $2 $4" = '--config /data/config.yaml --no-browser'
test "$(cat "$2")" = 'synthetic config'
case $3 in
    --codex-login) port=1455; callback=/auth/callback ;;
    --claude-login) port=54545; callback=/callback ;;
    --antigravity-login) port=51121; callback=/oauth-callback ;;
    *) exit 2 ;;
esac
export callback
exec socat "TCP4-LISTEN:$port,bind=127.0.0.1,reuseaddr,fork" EXEC:/response
GUEST
cat >"$scratch/response" <<'GUEST'
#!/bin/sh
set -eu
IFS= read -r line
case $line in
    "GET $callback HTTP/"*) ;;
    *) exit 2 ;;
esac
while IFS= read -r line; do
    [ "$line" != "$(printf '\r')" ] || break
done
printf 'saved by synthetic login\n' > /data/ci-auth
printf 'HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nOK'
GUEST

docker build --build-arg "BASE=$relay_image" --tag "$image" "$scratch"
image_id=$(docker image inspect --format '{{.Id}}' "$image")
docker volume create "$volume" >/dev/null
docker network create --internal "$workspace" >/dev/null

data() {
    docker run --rm --network none --mount "type=volume,source=$volume,target=/data" \
        --entrypoint /bin/sh "$image_id" -ec "$1"
}
data 'printf "synthetic config\n" > /data/config.yaml; printf "existing data\n" > /data/keep'

export OAUTH_SOURCE="$root/lib/engines/docker.sh" OAUTH_GUEST=
probe() {
    curl --noproxy '*' -fsS --max-time 1 "http://127.0.0.1:$port/$1"
}
for provider in codex:1455:auth/callback claude:54545:callback antigravity:51121:oauth-callback; do
    IFS=: read -r name port path <<<"$provider"
    relay=$(engine_proxy_oauth_relay_up '' "$file" "$project" "$relay_image" "$port")
    guest=$(engine_proxy_oauth_guest_create '' "$project" "$relay" "$image_id" "$volume" "--$name-login")
    export OAUTH_GUEST=$guest
    script -qefc 'exec bash -c '\''source "$OAUTH_SOURCE"; engine_proxy_oauth_guest_attach "" "$OAUTH_GUEST"'\''' \
        /dev/null </dev/null >"$scratch/terminal" 2>&1 &
    pty=$!

    response=
    for _ in {1..20}; do
        if response=$(probe "$path" 2>/dev/null) && [[ $response == OK ]]; then break; fi
        sleep 0.25
    done
    [[ $response == OK ]]
    data 'test "$(cat /data/ci-auth)" = "saved by synthetic login"; test "$(cat /data/keep)" = "existing data"'
    if [[ $name == codex ]]; then
        relay_ip=$(docker inspect --format '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$relay")
        [[ $relay_ip =~ ^[0-9.]+$ ]]
        if docker run --rm --network "$workspace" "$relay_image" -u /dev/null "TCP4:$relay_ip:18318,connect-timeout=1"; then
            printf 'An isolated workspace reached the callback relay.\n' >&2
            exit 1
        fi
    fi

    engine_proxy_oauth_down '' "$file" "$project" "$relay_image" "$port" "$guest"
    guest=
    wait "$pty" || :
    pty=
    if timeout 1 bash -c '(: </dev/tcp/127.0.0.1/"$1")' _ "$port" 2>/dev/null; then
        printf 'OAuth callback port still published.\n' >&2
        exit 1
    fi
    [[ -z $(docker container ls -aq --filter "label=com.docker.compose.project=$project") ]]
    port=
done

printf 'Each temporary OAuth callback reached a loopback-only login listener; cleanup preserved the data volume.\n'
