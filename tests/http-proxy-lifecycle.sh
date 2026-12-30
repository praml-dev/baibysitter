#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "${BASH_SOURCE[0]%/*}/.." && pwd)
scratch=$(mktemp -d)
trap '[[ ${KEEP_HTTP_PROXY_FIXTURE:-0} == 1 ]] || rm -rf -- "$scratch"' EXIT
export B9R_ROOT="$root" B9R_ENGINE=docker B9R_RUNTIME=runc MOCK_LOG="$scratch/log" HOME="$scratch/home" PATH="$scratch/bin:$PATH"
mkdir -p "$scratch/bin" "$HOME"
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
  'image inspect b9r-proxy-http:3') [[ ${MOCK_IMAGE:-present} == present ]] ;;
  *'container inspect --format '*b9r-proxy-http) printf '%064d running squid b9r-proxy-http squid\n' 0 ;;
  'compose --project-name b9r-proxy-http --project-directory '*'/proxies/squid --file '*'/proxies/squid/compose.yaml --env-file /dev/null build --pull squid') : ;;
  'compose version --short')
    [[ ${MOCK_COMPOSE_VERSION:-2.40.3} != missing ]] || exit 1
    printf '%s\n' "${MOCK_COMPOSE_VERSION:-2.40.3}" ;;
  'compose --project-name b9r-proxy-http --project-directory '*'/proxies/squid --file '*'/proxies/squid/compose.yaml --env-file /dev/null config --quiet') : ;;
  'compose --project-name b9r-proxy-http --project-directory '*'/proxies/squid --file '*'/proxies/squid/compose.yaml --env-file /dev/null up --detach --no-deps --wait --wait-timeout 30 squid')
    [[ ${MOCK_UP_FAIL:-0} == 0 ]] || exit 75 ;;
  *' up --detach --no-deps --no-build --force-recreate --wait --wait-timeout 30 squid')
    [[ ${MOCK_UP_FAIL:-0} == 0 ]] || exit 75 ;;
  *) printf 'unexpected Docker invocation: %s\n' "$*" >&2; exit 97 ;;
esac
MOCK
chmod +x "$scratch/bin/docker"
proxy="$root/proxies/squid/proxy.sh"
compose="$root/proxies/squid/compose.yaml"
grep -Fxq 'FROM docker.io/ubuntu/squid:7.7-26.10_edge' "$root/proxies/squid/Dockerfile"
grep -Fxq 'COPY squid.conf /etc/squid/squid.conf' "$root/proxies/squid/Dockerfile"
grep -Fxq 'acl allowed_destination dstdomain -n "/etc/squid/http-proxy.allowlist"' "$root/proxies/squid/squid.conf"
grep -Fxq 'http_access deny all' "$root/proxies/squid/squid.conf"
! grep -Eq '^ENTRYPOINT|^CMD' "$root/proxies/squid/Dockerfile"
! grep -Eq '^    healthcheck:' "$compose"
! grep -Fq 'pebble services squid' "$compose"
grep -Fq 'gw_priority: 1' "$compose"
grep -Fxq '    pull_policy: never' "$compose"
! grep -Eq '^    ports:' "$compose"
# A missing local image is built through Compose before startup.
MOCK_IMAGE=missing bash "$proxy"
grep -Fq 'build --pull squid' "$MOCK_LOG"
grep -Fq 'up --detach --no-deps --wait --wait-timeout 30 squid' "$MOCK_LOG"
cmp -- "$root/proxies/squid/http-proxy.allowlist.default" "$HOME/.baibysitter/http-proxy.allowlist"
! grep -Eq -- '--publish| -p |container (create|start|rm)' "$MOCK_LOG"
# Update builds the policy-aware image without restarting the live proxy.
: >"$MOCK_LOG"
bash "$proxy" update
grep -Fq 'build --pull squid' "$MOCK_LOG"
! grep -Fq ' up ' "$MOCK_LOG"
# Repeated startup reconciles the same Compose service.
: >"$MOCK_LOG"
bash "$proxy"
grep -Fq 'up --detach --no-deps --wait --wait-timeout 30 squid' "$MOCK_LOG"
! grep -Fq 'build --pull squid' "$MOCK_LOG"
! grep -Eq 'container (create|start|rm)' "$MOCK_LOG"
# Reload recreates the proxy, not the workspace or image. Keep the operator's file.
: >"$MOCK_LOG"
printf '%s\n' '# local policy' '.example.org' '' 'sub.example.net' >"$scratch/edited"
mv "$scratch/edited" "$HOME/.baibysitter/http-proxy.allowlist"
cp "$HOME/.baibysitter/http-proxy.allowlist" "$scratch/expected"
bash "$root/b9r" http-proxy reload
cmp "$scratch/expected" "$HOME/.baibysitter/http-proxy.allowlist"
grep -Fq 'up --detach --no-deps --no-build --force-recreate --wait --wait-timeout 30 squid' "$MOCK_LOG"
! grep -Fq 'build --pull squid' "$MOCK_LOG"
# A failed Compose startup propagates without cleanup.
printf '%s\n' 'debian.org' >"$HOME/.baibysitter/http-proxy.allowlist"
: >"$MOCK_LOG"
if MOCK_UP_FAIL=1 bash "$proxy" >"$scratch/out" 2>"$scratch/err"; then exit 1; fi
grep -Fq 'Squid service did not start' "$scratch/err"
! grep -Eq 'container (rm|stop)' "$MOCK_LOG"
printf 'PASS: Squid native allowlist seeding, reload, and Compose failure handling.\n'
