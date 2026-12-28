#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "${BASH_SOURCE[0]%/*}/.." && pwd)
scratch=$(mktemp -d)
trap '[[ ${KEEP_HTTP_PROXY_FIXTURE:-0} == 1 ]] || rm -rf -- "$scratch"' EXIT
export MOCK_LOG="$scratch/log" MOCK_STATE="$scratch/state" PATH="$scratch/bin:$PATH"
mkdir -p "$scratch/bin"
: >"$MOCK_LOG"
cat >"$scratch/bin/docker" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$MOCK_LOG"
case "$*" in
  'container inspect --format {{.Id}} {{.State.Status}} {{index .Config.Labels "dev.baibysitter.proxy"}} b9r-proxy-http')
    [[ -e $MOCK_STATE ]] || exit 1
    read -r state owner <"$MOCK_STATE"
    printf 'proxy-id %s %s\n' "$state" "$owner" ;;
  'container ls --all --format {{.Names}}')
    [[ ${MOCK_FOREIGN:-0} == 1 ]] && echo b9r-proxy-http || : ;;
  'image inspect b9r-proxy-http:1') [[ ${MOCK_IMAGE:-present} == present ]] ;;
  'image build --tag b9r-proxy-http:1 '*) : ;;
  'network inspect '* )
    name=${*: -1}; case "$name" in
      b9r-workspaces) printf '%064d b9r-workspaces local bridge true false workspace true false isolated\n' 0 ;;
      b9r-internet-bridge) printf '%064d local bridge false egress\n' 0 ;;
      *) exit 1 ;;
    esac ;;
  'network ls '*) : ;;
  'network create '*) : ;;
  'container start '*) [[ ${MOCK_START_FAIL:-0} == 0 ]] || exit 1; printf 'running squid\n' >"$MOCK_STATE" ;;
  'container create '*) printf 'new-id\n'; printf 'running squid\n' >"$MOCK_STATE" ;;
  'container exec b9r-proxy-http /usr/bin/pebble services squid')
    [[ ${MOCK_READY:-yes} == yes ]] || exit 1
    printf 'Service  Startup  Current  Since\nsquid    enabled  active   now\n' ;;
  *) printf 'unexpected docker invocation: %s\n' "$*" >&2; exit 97 ;;
esac
MOCK
chmod +x "$scratch/bin/docker"
proxy="$root/proxies/squid/proxy.sh"
grep -Fxq 'FROM docker.io/ubuntu/squid:7.2-26.04_stable@sha256:d7071432c0d1966bbae3ca2663a26392acbd98d7472a3fbc6147d9da5e5e652f' "$root/proxies/squid/Dockerfile"
grep -Fxq 'COPY squid.conf /etc/squid/squid.conf' "$root/proxies/squid/Dockerfile"
grep -Fxq 'cache_effective_user _daemon_' "$root/proxies/squid/squid.conf"
grep -Fxq 'http_port 0.0.0.0:3128' "$root/proxies/squid/squid.conf"
grep -Fxq 'http_access allow all' "$root/proxies/squid/squid.conf"
grep -Fxq 'cache deny all' "$root/proxies/squid/squid.conf"
grep -Fxq 'access_log none' "$root/proxies/squid/squid.conf"
! grep -Eq '^acl ' "$root/proxies/squid/squid.conf"
test "$(grep -c '^http_access ' "$root/proxies/squid/squid.conf")" = 1
# First startup creates only the labeled, restartable, un-published two-network proxy.
bash "$proxy"
grep -Fq 'container create --name b9r-proxy-http --label dev.baibysitter.proxy=squid --restart unless-stopped --network name=b9r-internet-bridge,gw-priority=1 --network b9r-workspaces --sysctl net.ipv4.ip_forward=0 b9r-proxy-http:1' "$MOCK_LOG"
if grep -E -- '--publish| -p ' "$MOCK_LOG"; then exit 1; fi
# A running owned proxy is left in place.
: >"$MOCK_LOG"
bash "$proxy"
! grep -Eq 'container (create|start)' "$MOCK_LOG"
# An owned stopped proxy is restarted, not replaced.
printf 'exited squid\n' >"$MOCK_STATE"
: >"$MOCK_LOG"
bash "$proxy"
grep -Fxq 'container start proxy-id' "$MOCK_LOG"
! grep -q 'container create' "$MOCK_LOG"
# Existing foreign ownership and ambiguous inspection failures are preserved.
printf 'running foreign\n' >"$MOCK_STATE"
if bash "$proxy" >"$scratch/out" 2>"$scratch/err"; then exit 1; fi
grep -Fq 'container name is already in use' "$scratch/err"
rm "$MOCK_STATE"
if MOCK_FOREIGN=1 bash "$proxy" >"$scratch/out" 2>"$scratch/err"; then exit 1; fi
grep -Fq 'could not inspect existing container' "$scratch/err"
# Startup errors and readiness timeouts propagate without deleting containers.
printf 'exited squid\n' >"$MOCK_STATE"
if MOCK_READY=no bash "$proxy" >"$scratch/out" 2>"$scratch/err"; then exit 1; fi
grep -Fq 'Squid service did not become active' "$scratch/err"
! grep -Eq 'bash|container logs' "$MOCK_LOG"
printf 'exited squid\n' >"$MOCK_STATE"
: >"$MOCK_LOG"
if MOCK_START_FAIL=1 bash "$proxy" >"$scratch/out" 2>"$scratch/err"; then exit 1; fi
# Start failure is returned by Docker and no cleanup/removal is attempted.
grep -Fq 'container start proxy-id' "$MOCK_LOG"
! grep -q 'container rm' "$MOCK_LOG"
printf 'PASS: HTTP proxy lifecycle ownership, idempotence, readiness, and failures.\n'
