#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "${BASH_SOURCE[0]%/*}/.." && pwd)
scratch=$(mktemp -d)
trap '[[ ${KEEP_HTTP_PROXY_FIXTURE:-0} == 1 ]] || rm -rf -- "$scratch"' EXIT
# Use a separate checkout and HOME so the test cannot edit operator policy.
mkdir -p "$scratch/checkout"
cp -a "$root/"{b9r,lib,modules,proxies} "$scratch/checkout/"
root="$scratch/checkout"
rm -f -- "$root/proxies/squid/config/allowlist-custom"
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
  'container exec '*' /usr/sbin/squid-gnutls -f /etc/squid/squid.conf -k parse')
    [[ ${MOCK_PARSE_FAIL:-0} == 0 ]] || exit 78 ;;
  'container exec '*' /usr/sbin/squid-gnutls -f /etc/squid/squid.conf -k reconfigure') : ;;
  *) printf 'unexpected Docker invocation: %s\n' "$*" >&2; exit 97 ;;
esac
MOCK
chmod +x "$scratch/bin/docker"
proxy="$root/proxies/squid/proxy.sh"
compose="$root/proxies/squid/compose.yaml"
grep -Fxq 'FROM docker.io/ubuntu/squid:7.7-26.10_edge' "$root/proxies/squid/Dockerfile"
grep -Fxq 'COPY squid-include.conf /etc/squid/squid.conf' "$root/proxies/squid/Dockerfile"
grep -Fxq 'include /etc/b9r/squid/squid.conf' "$root/proxies/squid/squid-include.conf"
config="$root/proxies/squid/config"
grep -Fxq 'acl default_domains dstdomain -n "/etc/b9r/squid/allowlist-default"' "$config/squid.conf"
grep -Fxq 'acl custom_domains dstdomain -n "/etc/b9r/squid/allowlist-custom"' "$config/squid.conf"
grep -Fxq 'http_access deny all' "$config/squid.conf"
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
test -f "$config/allowlist-custom"
test ! -s "$config/allowlist-custom"
test ! -e "$HOME/.baibysitter"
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
# Reload validates then signals the same owned proxy. Keep the operator's file.
: >"$MOCK_LOG"
printf '%s\n' '# local policy' '.example.org' '' 'sub.example.net' >"$scratch/edited"
mv "$scratch/edited" "$config/allowlist-custom"
cp "$config/allowlist-custom" "$scratch/expected"
bash "$root/b9r" http-proxy reload
cmp "$scratch/expected" "$config/allowlist-custom"
grep -Fq 'squid-gnutls -f /etc/squid/squid.conf -k parse' "$MOCK_LOG"
grep -Fq 'squid-gnutls -f /etc/squid/squid.conf -k reconfigure' "$MOCK_LOG"
! grep -Eq ' (build|up) ' "$MOCK_LOG"
: >"$MOCK_LOG"
if MOCK_PARSE_FAIL=1 bash "$proxy" reload >"$scratch/out" 2>"$scratch/err"; then exit 1; fi
grep -Fq 'invalid Squid configuration' "$scratch/err"
! grep -Fq 'squid-gnutls -f /etc/squid/squid.conf -k reconfigure' "$MOCK_LOG"
# A failed Compose startup propagates without cleanup.
printf '%s\n' 'debian.org' >"$config/allowlist-custom"
: >"$MOCK_LOG"
if MOCK_UP_FAIL=1 bash "$proxy" >"$scratch/out" 2>"$scratch/err"; then exit 1; fi
grep -Fq 'Squid service did not start' "$scratch/err"
! grep -Eq 'container (rm|stop)' "$MOCK_LOG"
printf 'PASS: Squid native allowlist seeding, reload, and Compose failure handling.\n'
