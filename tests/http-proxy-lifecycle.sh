#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "${BASH_SOURCE[0]%/*}/.." && pwd)
scratch=$(mktemp -d)
trap '[[ ${KEEP_HTTP_PROXY_FIXTURE:-0} == 1 ]] || rm -rf -- "$scratch"' EXIT
export B9R_ROOT="$root" B9R_ENGINE=docker B9R_RUNTIME=runc MOCK_LOG="$scratch/log" PATH="$scratch/bin:$PATH"
mkdir -p "$scratch/bin"
: >"$MOCK_LOG"
cat >"$scratch/bin/docker" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$MOCK_LOG"
case "$*" in
  'network inspect '*)
    name=${*: -1}
    case "$name" in
      b9r-workspaces) printf '%064d b9r-workspaces local bridge true false workspace true false isolated\n' 0 ;;
      b9r-internet-bridge) printf '%064d local bridge false egress\n' 0 ;;
      *) exit 1 ;;
    esac ;;
  'network ls '*) : ;;
  'network create '*) : ;;
  'image inspect b9r-proxy-http:1') [[ ${MOCK_IMAGE:-present} == present ]] ;;
  'compose --project-name b9r-proxy-http --project-directory '*'/proxies/squid --file '*'/proxies/squid/compose.yaml --env-file /dev/null build --pull squid') : ;;
  'compose version --short')
    [[ ${MOCK_COMPOSE_VERSION:-2.40.3} != missing ]] || exit 1
    printf '%s\n' "${MOCK_COMPOSE_VERSION:-2.40.3}" ;;
  'compose --project-name b9r-proxy-http --project-directory '*'/proxies/squid --file '*'/proxies/squid/compose.yaml --env-file /dev/null config --quiet') : ;;
  'compose --project-name b9r-proxy-http --project-directory '*'/proxies/squid --file '*'/proxies/squid/compose.yaml --env-file /dev/null up --detach --no-deps --wait --wait-timeout 30 squid')
    [[ ${MOCK_UP_FAIL:-0} == 0 ]] || exit 75 ;;
  *) printf 'unexpected Docker invocation: %s\n' "$*" >&2; exit 97 ;;
esac
MOCK
chmod +x "$scratch/bin/docker"
proxy="$root/proxies/squid/proxy.sh"
compose="$root/proxies/squid/compose.yaml"
grep -Fxq 'FROM docker.io/ubuntu/squid:7.7-26.10_edge' "$root/proxies/squid/Dockerfile"
grep -Fxq 'COPY squid.conf /etc/squid/squid.conf' "$root/proxies/squid/Dockerfile"
grep -Fxq 'cache_effective_user _daemon_' "$root/proxies/squid/squid.conf"
grep -Fxq 'http_port 0.0.0.0:3128' "$root/proxies/squid/squid.conf"
grep -Fxq 'http_access allow all' "$root/proxies/squid/squid.conf"
grep -Fxq 'cache deny all' "$root/proxies/squid/squid.conf"
grep -Fxq 'access_log stdio:/dev/stdout squid' "$root/proxies/squid/squid.conf"
! grep -Eq '^acl ' "$root/proxies/squid/squid.conf"
test "$(grep -c '^http_access ' "$root/proxies/squid/squid.conf")" = 1
grep -Fxq '      PEBBLE_VERBOSE: "1"' "$compose"
! grep -Eq '^    entrypoint:' "$compose"
! grep -Eq '^    command:' "$compose"
! grep -Eq '^    healthcheck:' "$compose"
! grep -Fq 'pebble services squid' "$compose"
grep -Fq 'gw_priority: 1' "$compose"
grep -Fxq '    pull_policy: never' "$compose"
! grep -Eq '^    ports:' "$compose"
# A missing local image is built through Compose before startup.
MOCK_IMAGE=missing bash "$proxy"
grep -Fq 'build --pull squid' "$MOCK_LOG"
grep -Fq 'up --detach --no-deps --wait --wait-timeout 30 squid' "$MOCK_LOG"
! grep -Eq -- '--publish| -p |container (create|start|rm)' "$MOCK_LOG"
# Repeated startup reconciles the same Compose service.
: >"$MOCK_LOG"
bash "$proxy"
grep -Fq 'up --detach --no-deps --wait --wait-timeout 30 squid' "$MOCK_LOG"
! grep -Fq 'build --pull squid' "$MOCK_LOG"
! grep -Eq 'container (create|start|rm)' "$MOCK_LOG"
# A failed Compose startup propagates without cleanup.
: >"$MOCK_LOG"
if MOCK_UP_FAIL=1 bash "$proxy" >"$scratch/out" 2>"$scratch/err"; then exit 1; fi
grep -Fq 'Squid service did not start' "$scratch/err"
! grep -Eq 'container (rm|stop)' "$MOCK_LOG"
printf 'PASS: Squid Compose lifecycle, Pebble log forwarding, no health check, and failure handling.\n'
