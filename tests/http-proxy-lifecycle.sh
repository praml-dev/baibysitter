#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "${BASH_SOURCE[0]%/*}/.." && pwd)
scratch=$(mktemp -d)
trap '[[ ${KEEP_HTTP_PROXY_FIXTURE:-0} == 1 ]] || rm -rf -- "$scratch"' EXIT
export B9R_ROOT="$root" B9R_ENGINE=docker B9R_RUNTIME=runc MOCK_LOG="$scratch/log" HOME="$scratch/home" PATH="$scratch/bin:$PATH"
mkdir -p "$scratch/bin" "$HOME"
export MOCK_SQUID_HELPER="$root/proxies/squid/start.sh"
: >"$MOCK_LOG"
cat >"$scratch/bin/squid" <<'MOCK'
#!/usr/bin/env bash
printf 'squid %s\n' "$*" >>"$MOCK_LOG"
MOCK
chmod +x "$scratch/bin/squid"
cat >"$scratch/bin/docker" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$MOCK_LOG"
# Run the actual entrypoint against an isolated file and a fake Squid binary.
run_squid() {
    sh <(sed -e 's@^config=/var/spool/squid/b9r.conf$@config=$MOCK_LOG.policy@' \
        -e 's@exec /usr/sbin/squid-gnutls@exec squid@' "$MOCK_SQUID_HELPER") "$@"
}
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
  'image inspect b9r-proxy-http:2') [[ ${MOCK_IMAGE:-present} == present ]] ;;
  *'container inspect --format '*b9r-proxy-http) printf '%064d running squid b9r-proxy-http squid\n' 0 ;;
  *'container exec --interactive '*' /usr/local/bin/b9r-squid reload')
    [[ ${MOCK_EXEC_FAIL:-0} == 0 ]] || exit 76
    run_squid reload ;;
  'compose --project-name b9r-proxy-http --project-directory '*'/proxies/squid --file '*'/proxies/squid/compose.yaml --env-file /dev/null build --pull squid') : ;;
  'compose version --short')
    [[ ${MOCK_COMPOSE_VERSION:-2.40.3} != missing ]] || exit 1
    printf '%s\n' "${MOCK_COMPOSE_VERSION:-2.40.3}" ;;
  'compose --project-name b9r-proxy-http --project-directory '*'/proxies/squid --file '*'/proxies/squid/compose.yaml --env-file /dev/null config --quiet') : ;;
  'compose --project-name b9r-proxy-http --project-directory '*'/proxies/squid --file '*'/proxies/squid/compose.yaml --env-file /dev/null up --detach --no-deps --wait --wait-timeout 30 squid')
    [[ ${MOCK_UP_FAIL:-0} == 0 ]] || exit 75
    run_squid ;;
  *) printf 'unexpected Docker invocation: %s\n' "$*" >&2; exit 97 ;;
esac
MOCK
chmod +x "$scratch/bin/docker"
proxy="$root/proxies/squid/proxy.sh"
compose="$root/proxies/squid/compose.yaml"
grep -Fxq 'FROM docker.io/ubuntu/squid:7.7-26.10_edge' "$root/proxies/squid/Dockerfile"
grep -Fxq 'COPY --chmod=0755 start.sh /usr/local/bin/b9r-squid' "$root/proxies/squid/Dockerfile"
grep -Fxq 'ENTRYPOINT ["/usr/local/bin/b9r-squid"]' "$root/proxies/squid/Dockerfile"
grep -Fq 'exec /usr/sbin/squid-gnutls -N' "$root/proxies/squid/start.sh"
grep -Fxq '      B9R_HTTP_PROXY_DOMAINS: ${B9R_HTTP_PROXY_DOMAINS?host allowlist is required}' "$compose"
grep -Fxq '      - policy:/var/spool/squid' "$compose"
grep -Fxq '  policy:' "$compose"
! grep -Eq '^    healthcheck:' "$compose"
! grep -Fq 'pebble services squid' "$compose"
grep -Fq 'gw_priority: 1' "$compose"
grep -Fxq '    pull_policy: never' "$compose"
! grep -Eq '^    ports:' "$compose"
# A missing local image is built through Compose before startup.
MOCK_IMAGE=missing bash "$proxy"
grep -Fq 'build --pull squid' "$MOCK_LOG"
grep -Fq 'up --detach --no-deps --wait --wait-timeout 30 squid' "$MOCK_LOG"
grep -Fxq 'acl allowed_destination dstdomain -n .debian.org .google.de .claude.ai' "$MOCK_LOG.policy"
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
# Reload applies edited domains without rebuilding and rejects unsafe data before engine mutation.
: >"$MOCK_LOG"
printf '%s\n' 'example.org' 'sub.example.net' >"$HOME/.baibysitter/http-proxy.allowlist"
bash "$proxy" reload
grep -Fxq 'acl allowed_destination dstdomain -n .example.org .sub.example.net' "$MOCK_LOG.policy"
grep -Fq ' -k reconfigure' "$MOCK_LOG"
if grep -Fq 'build --pull squid' "$MOCK_LOG"; then exit 1; fi
: >"$MOCK_LOG"
printf '%s\n' 'unapplied.example' >"$HOME/.baibysitter/http-proxy.allowlist"
bash "$proxy"
grep -Fxq 'acl allowed_destination dstdomain -n .example.org .sub.example.net' "$MOCK_LOG.policy"
if grep -Fq ' -k reconfigure' "$MOCK_LOG"; then exit 1; fi
: >"$MOCK_LOG"
printf '\n' >"$HOME/.baibysitter/http-proxy.allowlist"
bash "$proxy" reload
grep -Fxq 'http_access deny all' "$MOCK_LOG.policy"
if grep -Fq 'http_access allow' "$MOCK_LOG.policy"; then exit 1; fi
: >"$MOCK_LOG"
printf '%s\n' '127.0.0.1' >"$HOME/.baibysitter/http-proxy.allowlist"
if bash "$proxy" reload >"$scratch/out" 2>"$scratch/err"; then exit 1; fi
grep -Fq 'invalid HTTP proxy allowlist domain' "$scratch/err"
! grep -Fq 'container exec' "$MOCK_LOG"
# A failed Compose startup propagates without cleanup.
printf '%s\n' 'debian.org' >"$HOME/.baibysitter/http-proxy.allowlist"
: >"$MOCK_LOG"
if MOCK_UP_FAIL=1 bash "$proxy" >"$scratch/out" 2>"$scratch/err"; then exit 1; fi
grep -Fq 'Squid service did not start' "$scratch/err"
! grep -Eq 'container (rm|stop)' "$MOCK_LOG"
printf 'PASS: Squid policy lifecycle, reload, validation, and Compose failure handling.\n'
