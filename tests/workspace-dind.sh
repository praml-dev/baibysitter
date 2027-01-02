#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
scratch=$(mktemp -d)
# Isolate the fixture from the real Git SSH relay and its grants.
export B9R_GIT_SSH_DIR=none B9R_GIT_RELAY_STATE="$scratch/git-ssh"
guest_pid=
cleanup() {
    local status=$?
    if [[ -n $guest_pid ]]; then
        kill -TERM "$guest_pid" 2>/dev/null || :
        wait "$guest_pid" 2>/dev/null || :
    fi
    if (( status != 0 )); then
        for log in "$scratch"/{errors,calls} "$scratch/state/daemon.log"; do
            if [[ -f $log ]]; then printf '%s:\n' "$log" >&2; cat "$log" >&2; fi
        done
    fi
    rm -rf -- "$scratch"
}
trap cleanup EXIT

mkdir "$scratch/bin"
export PATH="$scratch/bin:$PATH" FIXTURE_SOURCE="$root/images/default-rootfs/usr/local/bin/b9r-workspace-helper"
export FIXTURE_STATE="$scratch/state" FIXTURE_CALLS="$scratch/calls"
export FIXTURE_APT_PROXY_CONFIG="$scratch/root/etc/apt/apt.conf.d/90-b9r-http-proxy"
export B9R_APT_PROXY=http://b9r-proxy-http:3128
export DOCKER_HOST=unix://"$scratch/external.sock" DOCKER_CONTEXT=external \
    DOCKER_CONFIG="$scratch/credentials" DOCKER_TLS=1 DOCKER_TLS_VERIFY=1 \
    DOCKER_CERT_PATH="$scratch/certs" DOCKER_API_VERSION=0.1

# Give the guest code a private test directory and short deadlines without
# exposing either override to real guest callers.
cat >"$scratch/guest" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
source "$FIXTURE_SOURCE"
state=$FIXTURE_STATE
apt_proxy_config=$FIXTURE_APT_PROXY_CONFIG
ready_seconds=3
stop_seconds=1
guest_main "$@"
STUB
cat >"$scratch/bin/dockerd" <<'STUB'
#!/usr/bin/env python3
import os, signal, socket, sys
state = os.environ["FIXTURE_STATE"]
mode = os.environ["FIXTURE_MODE"]
assert sys.argv[1:] == ["--config-file", state + "/daemon.json",
                        "--host", "unix://" + state + "/docker.sock",
                        "--pidfile", state + "/dockerd.pid"]
with open(state + "/dockerd.pid", "w") as f:
    print(os.getpid(), file=f)
print("fixture dockerd startup: " + mode, flush=True)
if mode == "early":
    sys.exit(71)
if mode == "timeout":
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
with socket.socket(socket.AF_UNIX) as s:
    if mode != "no-socket":
        s.bind(state + "/docker.sock")
        s.listen()
    while True:
        signal.pause()
STUB
cat >"$scratch/bin/docker" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
if [[ -n ${DOCKER_HOST-}${DOCKER_CONTEXT-}${DOCKER_CONFIG-}${DOCKER_TLS-}${DOCKER_TLS_VERIFY-}${DOCKER_CERT_PATH-}${DOCKER_API_VERSION-} ||
    $* != "--config $FIXTURE_STATE/client --host unix://$FIXTURE_STATE/docker.sock "* ]]; then
    # Model an ambient endpoint that would report success if used.
    printf 'external\n' >>"$FIXTURE_CALLS"
    printf '26.1.5\n'
    exit 0
fi
printf '%s\n' "${*:5}" >>"$FIXTURE_CALLS"
case "${*:5}" in
    'info --format {{.ServerVersion}}')
        if [[ $FIXTURE_MODE == timeout ]]; then exec sleep 30; fi
        printf '26.1.5\n' ;;
    'run --rm fixture') printf 'nested-fixture\n' ;;
    *) exit 99 ;;
esac
STUB
chmod +x "$scratch/guest" "$scratch/bin/"*

start() {
    export FIXTURE_MODE=$1
    rm -rf -- "$FIXTURE_STATE"
    : >"$FIXTURE_CALLS"
    "$scratch/guest" start >"$scratch/start-out" 2>"$scratch/start-error" &
    guest_pid=$!
}

stop() {
    kill -TERM "$guest_pid"
    wait "$guest_pid" || test "$?" = 143
    guest_pid=
}

start success
test "$("$scratch/guest" status)" = ready
test "$(cat "$FIXTURE_APT_PROXY_CONFIG")" = $'Acquire::http::Proxy "http://b9r-proxy-http:3128";\nAcquire::https::Proxy "http://b9r-proxy-http:3128";'
test "$(stat -c %a "$FIXTURE_APT_PROXY_CONFIG")" = 644
if B9R_APT_PROXY='file:///tmp/proxy' "$scratch/guest" start >"$scratch/invalid-out" 2>"$scratch/invalid-error"; then exit 1; fi
grep -Fq 'invalid B9R_APT_PROXY URL' "$scratch/invalid-error"
test "$(cat "$FIXTURE_APT_PROXY_CONFIG")" = $'Acquire::http::Proxy "http://b9r-proxy-http:3128";\nAcquire::https::Proxy "http://b9r-proxy-http:3128";'
test "$("$scratch/guest" docker run --rm fixture)" = nested-fixture
grep -Fxq 'info --format {{.ServerVersion}}' "$FIXTURE_CALLS"
grep -Fxq 'run --rm fixture' "$FIXTURE_CALLS"
if grep -Fxq external "$FIXTURE_CALLS"; then exit 1; fi
daemon_pid=$(<"$FIXTURE_STATE/dockerd.pid")
kill -0 "$daemon_pid"
stop
if kill -0 "$daemon_pid" 2>/dev/null; then exit 1; fi

for mode in early timeout no-socket; do
    start "$mode"
    result=$("$scratch/guest" status 2>"$scratch/errors")
    test "$result" = unavailable
    daemon_pid=$(<"$FIXTURE_STATE/dockerd.pid")
    if kill -0 "$daemon_pid" 2>/dev/null; then exit 1; fi
    test ! -S "$FIXTURE_STATE/docker.sock"
    grep -Fq "fixture dockerd startup: $mode" "$scratch/errors"
    case "$mode" in
        early) grep -Fq 'dockerd exited before becoming ready' "$scratch/errors" ;;
        timeout)
            grep -Fq 'dockerd did not respond within 3s' "$scratch/errors"
            grep -Fxq 'info --format {{.ServerVersion}}' "$FIXTURE_CALLS" ;;
        no-socket) test ! -s "$FIXTURE_CALLS" ;;
    esac
    kill -0 "$guest_pid"
    if "$scratch/guest" docker run --rm fixture 2>"$scratch/errors"; then exit 1; fi
    grep -Fq 'inner Docker is unavailable' "$scratch/errors"
    if grep -Eq '^external$|^run ' "$FIXTURE_CALLS"; then exit 1; fi
    stop
done
env -u B9R_APT_PROXY bash -c 'source "$FIXTURE_SOURCE"; apt_proxy_config=$FIXTURE_APT_PROXY_CONFIG; guest_configure_apt_proxy'
test ! -e "$FIXTURE_APT_PROXY_CONFIG"
# Intercept the final exec so the fixture can check shell arguments without root.
guest_shell_fixture() {
    bash -eu -c 'source "$FIXTURE_SOURCE"; exec() { printf "%s\n" "$@"; }; guest_main shell "$@"' _ "$@"
}
expected=$(printf '%s\n' /usr/bin/setpriv --reuid 1200 --regid 1300 --init-groups -- \
    /usr/bin/env HOME=/home/alice /bin/bash -c 'cd -- "$HOME" && exec /bin/bash -i')
test "$(guest_shell_fixture alice 1200 1300)" = "$expected"
for identity in '' 'root 1200 1300' 'alice 0 1300' 'alice 1200 0' 'alice 4294967296 1300'; do
    read -r -a args <<<"$identity"
    status=0
    guest_shell_fixture "${args[@]}" >"$scratch/shell-out" 2>"$scratch/errors" || status=$?
    test "$status" = 2
    test ! -s "$scratch/shell-out"
    grep -Fq 'shell requires a non-root login, UID and GID' "$scratch/errors"
done
printf 'Workspace helper startup, endpoint, cleanup, APT proxy, and shell fixtures passed.\n'
