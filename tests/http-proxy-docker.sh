#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "${BASH_SOURCE[0]%/*}/.." && pwd)
export B9R_ROOT="$root" B9R_ENGINE=docker B9R_RUNTIME=runc
# Use a disposable checkout, with a different HOME, for the policy edits.
fixture=$(mktemp -d)
mkdir "$fixture/checkout" "$fixture/home"
cp -a "$root/"{b9r,lib,modules,images,proxies,hooks} "$fixture/checkout/"
root="$fixture/checkout"
export B9R_ROOT="$root" HOME="$fixture/home"
cd "$root"
policy="$root/proxies/squid/config/allowlist-custom"
rm -f -- "$policy"
name=b9r-http-proxy-ci-${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-1}
trap './b9r rm --name "$name" >/dev/null 2>&1 || true; rm -rf -- "$fixture"' EXIT
create_status=0
./b9r create debian-13-minimal as "$name" >"${RUNNER_TEMP:-/tmp}/http-proxy-create.log" 2>&1 || create_status=$?
cat "${RUNNER_TEMP:-/tmp}/http-proxy-create.log"
if (( create_status != 0 )); then
    grep -Fq "workspace $name was created, but inference setup failed" "${RUNNER_TEMP:-/tmp}/http-proxy-create.log"
fi
docker inspect "$name" >/dev/null
proxy_id=$(docker inspect --format '{{.Id}}' b9r-proxy-http)
test "$(docker inspect --format '{{.State.Running}}' b9r-proxy-http)" = true
test -z "$(docker port b9r-proxy-http)"
# A second Compose reconciliation must leave the running Squid container unchanged.
bash "$root/proxies/squid/proxy.sh"
test "$(docker inspect --format '{{.Id}}' b9r-proxy-http)" = "$proxy_id"
# Squid reads the exact files from the active checkout.
for file in squid.conf allowlist-default allowlist-custom; do
    cmp "$root/proxies/squid/config/$file" <(docker exec b9r-proxy-http cat "/etc/squid/$file")
done
test ! -s "$policy"
run() { docker exec "$name" "$@"; }
# Non-login commands and interactive shells inherit the workspace environment.
./b9r run --name "$name" -- curl --fail --silent --show-error --max-time 30 http://deb.debian.org/ >/dev/null
./b9r run --name "$name" -- curl --fail --silent --show-error --max-time 30 https://downloads.claude.ai/claude-code/apt/stable/dists/stable/InRelease >/dev/null
# An unlisted hostname must be denied before DNS lookup, not just unreachable.
test "$(run curl -sS --max-time 10 -o /dev/null -w '%{http_code}' http://notdebian.org/)" = 403
connect=$(run curl -s --max-time 10 -o /dev/null -w '%{http_connect}' https://notdebian.org/ || :)
test "$connect" = 403
proxy_logs=$(docker logs b9r-proxy-http 2>&1)
grep -Fq 'deb.debian.org' <<<"$proxy_logs"
grep -Fq 'downloads.claude.ai:443' <<<"$proxy_logs"
! grep -Fq 'GET /v1/services?names=squid' <<<"$proxy_logs"
printf 'printf "proxy=%%s no_proxy=%%s\\n" "$http_proxy" "$no_proxy"\nexit\n' |
    script -qefc "./b9r shell --name $name" /dev/null >"${RUNNER_TEMP:-/tmp}/http-proxy-shell.log"
grep -Fq 'proxy=http://b9r-proxy-http:3128 no_proxy=localhost,127.0.0.1,::1,b9r-proxy-llm,b9r-proxy-http' "${RUNNER_TEMP:-/tmp}/http-proxy-shell.log"
# Resolve an internal service to loopback and assert curl bypasses Squid.
status=0
./b9r run --name "$name" -- curl --verbose --connect-timeout 2 --resolve b9r-proxy-llm:9:127.0.0.1 http://b9r-proxy-llm:9/ >"${RUNNER_TEMP:-/tmp}/http-proxy-internal.log" 2>&1 || status=$?
test "$status" = 7
grep -Fq '127.0.0.1:9' "${RUNNER_TEMP:-/tmp}/http-proxy-internal.log"
# Exercise the real optional HTTPS APT repository without including it in the minimal recipe.
run mkdir -p /etc/apt/keyrings /etc/apt/sources.list.d
docker cp "$root/images/default-rootfs/etc/apt/keyrings/claude-code.asc" "$name:/etc/apt/keyrings/claude-code.asc"
docker cp "$root/images/default-rootfs/etc/apt/sources.list.d/claude-code.list" "$name:/etc/apt/sources.list.d/claude-code.list"
# sudo strips proxy variables, so APT reads its system-wide configuration.
run sh -ec 'test -s /etc/apt/apt.conf.d/90-b9r-http-proxy; sudo apt-get update 2>&1 | tee /tmp/http-proxy-apt-update.log; ! grep -E "^(Err:|W: Failed to fetch|E: )" /tmp/http-proxy-apt-update.log; ls /var/lib/apt/lists/*Packages* >/dev/null; ls /var/lib/apt/lists/*claude*InRelease >/dev/null'
# The native custom ACL is initially empty, independent of the default ACL.
connect_status() {
    run curl -s --max-time 10 -o /dev/null -w '%{http_connect}' https://example.org/ || :
}
test "$(connect_status)" = 403
# Add and del atomically replace the custom file and invoke a native reload.
# The same directory bind and container must remain in use.
check_custom() {
    cmp "$policy" <(docker exec b9r-proxy-http cat /etc/squid/allowlist-custom)
    test "$(docker inspect --format '{{.Id}}' b9r-proxy-http)" = "$proxy_id"
}
await_connect_status() {
    local expected=$1 status
    for _ in {1..10}; do
        status=$(connect_status)
        [[ $status == "$expected" ]] && return 0
        sleep 1
    done
    printf 'Expected CONNECT %s, got %s\n' "$expected" "$status" >&2
    return 1
}
./b9r http-proxy add example.org another.example.invalid
check_custom
await_connect_status 200
./b9r http-proxy del example.org another.example.invalid
check_custom
await_connect_status 403
run curl --fail --silent --show-error --max-time 30 http://deb.debian.org/ >/dev/null
printf 'PASS: native Squid defaults/custom allowlist and reload on the same container.\n'
