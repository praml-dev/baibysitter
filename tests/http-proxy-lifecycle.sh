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
  *'container inspect --format '*b9r-proxy-http)
    case "${MOCK_PROXY:-running}" in
      missing) exit 1 ;;
      stopped) printf '%064d exited squid b9r-proxy-http squid\n' 0 ;;
      foreign) printf '%064d running foreign b9r-proxy-http squid\n' 0 ;;
      *) printf '%064d running squid b9r-proxy-http squid\n' 0 ;;
    esac ;;
  'container ls --all --format {{.Names}}')
    [[ ${MOCK_PROXY:-running} == missing ]] || printf 'b9r-proxy-http\n'
    : ;;
  'compose --project-name b9r-proxy-http --project-directory '*'/proxies/squid --file '*'/proxies/squid/compose.yaml --env-file /dev/null pull squid') : ;;
  'compose version --short')
    [[ ${MOCK_COMPOSE_VERSION:-2.40.3} != missing ]] || exit 1
    printf '%s\n' "${MOCK_COMPOSE_VERSION:-2.40.3}" ;;
  'compose --project-name b9r-proxy-http --project-directory '*'/proxies/squid --file '*'/proxies/squid/compose.yaml --env-file /dev/null config --quiet') : ;;
  'compose --project-name b9r-proxy-http --project-directory '*'/proxies/squid --file '*'/proxies/squid/compose.yaml --env-file /dev/null up --detach --no-deps --wait --wait-timeout 30 squid')
    [[ ${MOCK_UP_FAIL:-0} == 0 ]] || exit 75 ;;
  'container exec '*' /usr/sbin/squid-gnutls -f /etc/squid/squid.conf -k reconfigure') : ;;
  *) printf 'unexpected Docker invocation: %s\n' "$*" >&2; exit 97 ;;
esac
MOCK
chmod +x "$scratch/bin/docker"
proxy="$root/proxies/squid/proxy.sh"
compose="$root/proxies/squid/compose.yaml"
test ! -e "$root/proxies/squid/Dockerfile"
config="$root/proxies/squid/config"
grep -Fxq 'acl default_domains dstdomain -n "/etc/squid/allowlist-default"' "$config/squid.conf"
grep -Fxq 'acl custom_domains dstdomain -n "/etc/squid/allowlist-custom"' "$config/squid.conf"
grep -Fxq 'http_access deny all' "$config/squid.conf"
! grep -Eq '^    healthcheck:' "$compose"
! grep -Fq 'pebble services squid' "$compose"
grep -Fq 'gw_priority: 1' "$compose"
grep -Fxq '    pull_policy: missing' "$compose"
! grep -Eq '^    ports:' "$compose"
# Listing and completion do not need a proxy or create a custom list.
bash "$root/b9r" http-proxy list >"$scratch/out"
grep -Fxq 'Default:' "$scratch/out"
grep -Fxq '.debian.org' "$scratch/out"
grep -Fxq 'Custom:' "$scratch/out"
test "$(bash "$root/b9r" http-proxy --complete 1 '')" = $'add\ndel\nlist\nreload'
test ! -e "$config/allowlist-custom"
test ! -s "$MOCK_LOG"
# Compose pulls the official image on demand when starting.
bash "$proxy"
! grep -Fq 'pull squid' "$MOCK_LOG"
grep -Fq 'up --detach --no-deps --wait --wait-timeout 30 squid' "$MOCK_LOG"
test -f "$config/allowlist-custom"
test ! -s "$config/allowlist-custom"
test ! -e "$HOME/.baibysitter"
! grep -Eq -- '--publish| -p |container (create|start|rm)' "$MOCK_LOG"
# Update pulls the upstream image without restarting the live proxy.
: >"$MOCK_LOG"
bash "$proxy" update
grep -Fq 'pull squid' "$MOCK_LOG"
! grep -Fq ' up ' "$MOCK_LOG"
# Repeated startup reconciles the same Compose service.
: >"$MOCK_LOG"
bash "$proxy"
grep -Fq 'up --detach --no-deps --wait --wait-timeout 30 squid' "$MOCK_LOG"
! grep -Fq 'pull squid' "$MOCK_LOG"
! grep -Eq 'container (create|start|rm)' "$MOCK_LOG"
# Reload signals the same owned proxy. Keep the operator's file.
: >"$MOCK_LOG"
printf '%s\n' '.example.org' 'sub.example.net' >"$scratch/edited"
mv "$scratch/edited" "$config/allowlist-custom"
cp "$config/allowlist-custom" "$scratch/expected"
bash "$root/b9r" http-proxy reload
cmp "$scratch/expected" "$config/allowlist-custom"
grep -Fq 'squid-gnutls -f /etc/squid/squid.conf -k reconfigure' "$MOCK_LOG"
! grep -Eq ' (build|pull|up) ' "$MOCK_LOG"
# Multi-domain add sorts and deduplicates; del matches entire domain lines.
cp "$config/allowlist-default" "$scratch/default"
: >"$MOCK_LOG"
bash "$root/b9r" http-proxy add .example.org example.org another.example.net another.example.net
printf '%s\n' .example.org another.example.net example.org sub.example.net >"$scratch/sorted"
cmp "$scratch/sorted" "$config/allowlist-custom"
test "$(grep -Fc ' -k reconfigure' "$MOCK_LOG")" = 1
test "$(bash "$root/b9r" http-proxy --complete 2 del '')" = "$(cat "$scratch/sorted")"
: >"$MOCK_LOG"
bash "$root/b9r" http-proxy del example.org another.example.net absent.example.net
cmp "$scratch/expected" "$config/allowlist-custom"
cmp "$scratch/default" "$config/allowlist-default"
test "$(grep -Fc ' -k reconfigure' "$MOCK_LOG")" = 1
# Editing before the first workspace or while the managed proxy is stopped is allowed.
: >"$MOCK_LOG"
MOCK_PROXY=missing bash "$root/b9r" http-proxy add offline.example.net
MOCK_PROXY=stopped bash "$root/b9r" http-proxy del offline.example.net
! grep -Fq ' -k reconfigure' "$MOCK_LOG"
cmp "$scratch/expected" "$config/allowlist-custom"
# A multi-domain invocation with a malformed argument must not partially edit.
if bash "$root/b9r" http-proxy add valid.example.net $'bad\nvalue' >"$scratch/out" 2>"$scratch/err"; then exit 1; fi
cmp "$scratch/expected" "$config/allowlist-custom"
# Deleting every domain is successful (grep returns 1 for an empty result).
bash "$root/b9r" http-proxy del .example.org sub.example.net
test ! -s "$config/allowlist-custom"
# A failed Compose startup propagates without cleanup.
printf '%s\n' 'debian.org' >"$config/allowlist-custom"
: >"$MOCK_LOG"
if MOCK_UP_FAIL=1 bash "$proxy" >"$scratch/out" 2>"$scratch/err"; then exit 1; fi
grep -Fq 'Squid service did not start' "$scratch/err"
! grep -Eq 'container (rm|stop)' "$MOCK_LOG"
printf 'PASS: Squid native allowlist seeding, reload, and Compose failure handling.\n'
