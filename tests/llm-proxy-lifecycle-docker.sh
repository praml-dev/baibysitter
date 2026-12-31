#!/usr/bin/env bash
# Disposable GitHub Actions runner only. Never run against a development daemon.
set -euo pipefail
[[ ${GITHUB_ACTIONS-} == true && ${RUNNER_ENVIRONMENT-} == github-hosted ]]
cd -- "$(dirname -- "$0")/.."
cli="$PWD/b9r"

# Synthetic inference key in this disposable checkout; no provider credentials.
sed -i 's/#INSERT_API_KEY_HERE/b9r-ci-inference-only/' proxies/cliproxyapi/config-template.yaml
proxy_relay_ports() {
  local id
  id=$(sudo docker ps --all \
    --filter label=com.docker.compose.project=b9r-proxy-llm-relay \
    --filter label=com.docker.compose.service=relay --format '{{.ID}}')
  [[ -z $id ]] && return 0
  [[ $id != *$'\n'* ]] || { echo 'Multiple CLIProxyAPI relays found' >&2; return 1; }
  sudo docker inspect --format '{{range $port, $bindings := .NetworkSettings.Ports}}{{range $bindings}}{{printf "%s:%s -> %s\n" .HostIp .HostPort $port}}{{end}}{{end}}' "$id"
}
sudo "$cli" llm-proxy setup
proxy_id=$(sudo docker inspect --format '{{.Id}}' b9r-proxy-llm)
test -z "$(sudo docker port b9r-proxy-llm)"
test "$(proxy_relay_ports)" = '127.0.0.1:8317 -> 8317/tcp'
proxy_status=$(sudo "$cli" llm-proxy status)
grep -Fxq '127.0.0.1:8317 -> 8317/tcp' <<<"$proxy_status"

http_status() {
  local path=$1
  shift
  curl --noproxy '*' --max-time 10 -sS -o /dev/null -w '%{http_code}' "$@" "http://${PROXY_CI_HOST:-127.0.0.1}:8317$path"
}
auth='Authorization: Bearer b9r-ci-inference-only'
unauthenticated=$(http_status /v1/models)
wrong_key=$(http_status /v1/models -H 'Authorization: Bearer b9r-ci-wrong-key')
authenticated=$(http_status /v1/models -H "$auth")
printf 'Inference status (missing, wrong, valid key): %s %s %s\n' "$unauthenticated" "$wrong_key" "$authenticated"
test "$unauthenticated $wrong_key $authenticated" = '401 401 200'
for route in /management.html /v8/management/config; do
  unauthenticated=$(http_status "$route")
  authenticated=$(http_status "$route" -H "$auth")
  printf '%s status (missing, valid inference key): %s %s\n' "$route" "$unauthenticated" "$authenticated"
  test "$unauthenticated $authenticated" = '404 404'
done

# Status must not restart this existing stopped container.
sudo docker exec b9r-proxy-llm sh -c 'echo synthetic-sign-in > /data/auth/ci-sentinel'
config_hash=$(sudo docker exec b9r-proxy-llm sha256sum /data/config.yaml)
sudo docker stop b9r-proxy-llm
status=0
sudo "$cli" llm-proxy status >"$RUNNER_TEMP/proxy-stopped.log" 2>&1 || status=$?
test "$status" = 1
if sudo "$cli" llm-proxy setup --publish none; then exit 1; fi
test "$(sudo docker inspect --format '{{.Id}} {{.State.Status}}' b9r-proxy-llm)" = "$proxy_id exited"
sudo "$cli" llm-proxy setup
test "$(sudo docker inspect --format '{{.Id}}' b9r-proxy-llm)" = "$proxy_id"
test -z "$(sudo docker port b9r-proxy-llm)"
test "$(proxy_relay_ports)" = '127.0.0.1:8317 -> 8317/tcp'
test "$(sudo docker exec b9r-proxy-llm sha256sum /data/config.yaml)" = "$config_hash"
sudo docker exec b9r-proxy-llm grep -Fxq synthetic-sign-in /data/auth/ci-sentinel

# Recreate once to verify that the managed data volume survives.
sudo docker rm -f "$proxy_id"
sudo "$cli" llm-proxy setup --publish none
ports=$(sudo docker port b9r-proxy-llm)
test -z "$ports"
test -z "$(proxy_relay_ports)"
test "$(sudo docker exec b9r-proxy-llm sha256sum /data/config.yaml)" = "$config_hash"
sudo docker exec b9r-proxy-llm grep -Fxq synthetic-sign-in /data/auth/ci-sentinel

# Rebind the existing proxy with the same image, volume and settings.
unpublished=$(sudo docker inspect --format '{{.Id}}' b9r-proxy-llm)
sudo "$cli" llm-proxy publish
published=$(sudo docker inspect --format '{{.Id}}' b9r-proxy-llm)
test "$published" = "$unpublished"
test -z "$(sudo docker port b9r-proxy-llm)"
test "$(proxy_relay_ports)" = '127.0.0.1:8317 -> 8317/tcp'
test "$(http_status /v1/models -H "$auth")" = 200

# A failed Compose replacement may leave the relay without an active binding.
image=$(sudo docker inspect --format '{{.Image}}' b9r-proxy-llm)
holder=$(sudo docker run --detach --pull never --publish 127.0.0.1:18318:8317 \
  --entrypoint /usr/bin/sleep "$image" infinity)
status=0
rebind_log="$RUNNER_TEMP/proxy-rebind-failure.log"
sudo "$cli" llm-proxy publish 127.0.0.1:18318 >"$rebind_log" 2>&1 || status=$?
cat "$rebind_log"
test "$status" = 1
grep -Fq 'port is already allocated' "$rebind_log"
sudo docker rm -f "$holder"
test "$(sudo docker inspect --format '{{.Id}} {{.State.Status}}' b9r-proxy-llm)" = "$published running"
test -z "$(proxy_relay_ports)"
# A new command retries the requested binding; there is no automatic rollback.
sudo "$cli" llm-proxy publish
test "$(proxy_relay_ports)" = '127.0.0.1:8317 -> 8317/tcp'
test "$(http_status /v1/models -H "$auth")" = 200

# Real setup-time management enable and rotation with disposable credentials. No password in argv.
bridge_management_status() {
  local path=$1 key=${2-}
  local -a client=(sudo docker run --rm -i --pull never --network b9r-workspaces --entrypoint /usr/bin/timeout "$image")
  {
    printf 'GET %s HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n' "$path"
    if [[ -n $key ]]; then printf 'Authorization: Bearer %s\r\n' "$key"; fi
    printf '\r\n'
  } | "${client[@]}" 10s bash -ec '
    exec 3<>/dev/tcp/"$1"/8317
    cat >&3
    read -r _ code _ <&3
    printf "%s\n" "$code"
  ' bash b9r-proxy-llm
}
management_status() {
  printf 'Authorization: Bearer %s\n' "$2" | http_status "$1" -H @-
}
non_management_hash() {
  sudo docker exec b9r-proxy-llm bash -o pipefail -ec '
    sed -E "/^  (allow-remote|secret-key|disable-control-panel):/d" /data/config.yaml | sha256sum'
}
sudo docker exec b9r-proxy-llm grep -Fxq '  allow-remote: false' /data/config.yaml
sudo docker exec b9r-proxy-llm cp -p /data/config.yaml /data/ci-original.yaml
baseline=$(non_management_hash)
first_password=$(od -An -N16 -tx1 /dev/urandom | tr -d '[:space:]')
next_password=$(od -An -N16 -tx1 /dev/urandom | tr -d '[:space:]')
printf '%s\n' "$first_password" |
  python3 tests/management-tty.py sudo "$cli" llm-proxy setup | tee "$RUNNER_TEMP/management-setup.log"
grep -Fq 'Management dashboard: http://127.0.0.1:8317/management.html' "$RUNNER_TEMP/management-setup.log"
test "$(sudo docker inspect --format '{{.Id}}' b9r-proxy-llm)" = "$published"
test "$(proxy_relay_ports)" = '127.0.0.1:8317 -> 8317/tcp'
sudo docker exec b9r-proxy-llm grep -Fxq '  allow-remote: true' /data/config.yaml
route=/v8/management/config
codes="$(http_status "$route") $(management_status "$route" b9r-ci-wrong) $(management_status "$route" "$first_password")"
test "$codes" = '401 401 200'
# A client on the shared bridge must not get management access with an inference key.
codes="$(bridge_management_status "$route") $(bridge_management_status "$route" b9r-ci-inference-only) $(bridge_management_status "$route" "$first_password")"
test "$codes" = '401 401 200'
test "$(http_status /v1/models)" = 401
test "$(http_status /v1/models -H "$auth")" = 200
management_hash=$(sudo docker exec b9r-proxy-llm sha256sum /data/config.yaml)
sudo "$cli" llm-proxy publish 0.0.0.0:8317
test "$(sudo docker exec b9r-proxy-llm sha256sum /data/config.yaml)" = "$management_hash"
wildcard=$(sudo docker inspect --format '{{.Id}}' b9r-proxy-llm)
runner_ipv4=$(ip -4 route get 192.0.2.1 | awk '{for (i=1; i<NF; i++) if ($i=="src") {print $(i+1); exit}}')
test -n "$runner_ipv4"
[[ $runner_ipv4 != 127.* ]]
printf 'y\n%s\n' "$next_password" |
  python3 tests/management-tty.py sudo "$cli" llm-proxy setup
test "$(sudo docker inspect --format '{{.Id}}' b9r-proxy-llm)" = "$wildcard"
test "$(proxy_relay_ports)" = '0.0.0.0:8317 -> 8317/tcp'
sudo docker exec b9r-proxy-llm grep -Fxq '  allow-remote: true' /data/config.yaml
export PROXY_CI_HOST=$runner_ipv4
codes="$(http_status "$route") $(management_status "$route" b9r-ci-wrong) $(management_status "$route" "$first_password") $(management_status "$route" "$next_password")"
test "$codes" = '401 401 401 200'
test "$(http_status /v1/models)" = 401
test "$(http_status /v1/models -H "$auth")" = 200
unset PROXY_CI_HOST
test "$(non_management_hash)" = "$baseline"
sudo docker exec b9r-proxy-llm grep -Fxq synthetic-sign-in /data/auth/ci-sentinel
# Include service logs and the on-disk config in the no-plaintext check.
if { sudo docker logs b9r-proxy-llm 2>&1; sudo docker exec b9r-proxy-llm cat /data/config.yaml; } |
  grep -Ff <(printf '%s\n' "$first_password" "$next_password") >/dev/null; then
  echo 'Plaintext management password found in service logs or config' >&2
  exit 1
fi
sudo "$cli" llm-proxy publish
test "$(proxy_relay_ports)" = '127.0.0.1:8317 -> 8317/tcp'
# A relay-only port change keeps the service running while checking
# that management credential rotation took effect.
test "$(management_status "$route" "$first_password") $(management_status "$route" "$next_password")" = '401 200'
sudo docker exec b9r-proxy-llm mv /data/ci-original.yaml /data/config.yaml
sudo docker restart b9r-proxy-llm
sudo "$cli" llm-proxy setup

sudo "$cli" llm-proxy publish 127.0.0.1:18317
test "$(proxy_relay_ports)" = '127.0.0.1:18317 -> 8317/tcp'
sudo "$cli" llm-proxy unpublish
ports=$(sudo docker port b9r-proxy-llm)
test -z "$ports"
test -z "$(proxy_relay_ports)"
status=0
curl --noproxy '*' --max-time 5 -sS -o /dev/null http://127.0.0.1:18317/v1/models || status=$?
test "$status" = 7
test "$(sudo docker inspect --format '{{.Image}}' b9r-proxy-llm)" = "$image"
test "$(sudo docker exec b9r-proxy-llm sha256sum /data/config.yaml)" = "$config_hash"
sudo docker exec b9r-proxy-llm grep -Fxq synthetic-sign-in /data/auth/ci-sentinel
names=$(sudo docker ps --all --filter name=b9r-proxy-llm --format '{{.Names}}')
test "$names" = b9r-proxy-llm

# Relay changes leave even container-local service files untouched.
unchanged=$(sudo docker inspect --format '{{.Id}}' b9r-proxy-llm)
sudo docker exec b9r-proxy-llm touch /tmp/ci-container-local
sudo "$cli" llm-proxy publish
test "$(sudo docker inspect --format '{{.Id}}' b9r-proxy-llm)" = "$unchanged"
sudo docker exec b9r-proxy-llm test -f /tmp/ci-container-local
