#!/bin/bash

# Installed as /usr/local/bin/b9r-dind. Only the guest owns this state.
state=/run/b9r-dind
ready_seconds=45
stop_seconds=5
daemon_pid=

# Args: Docker CLI arguments. Use this guest's socket and an empty client config.
guest_docker() {
    env -u DOCKER_HOST -u DOCKER_CONTEXT -u DOCKER_CONFIG -u DOCKER_CERT_PATH \
        -u DOCKER_TLS -u DOCKER_TLS_VERIFY -u DOCKER_API_VERSION \
        docker --config "$state/client" --host "unix://$state/docker.sock" "$@"
}

# No arguments. Require a server version, not just a socket or CLI exit code.
guest_probe() {
    [[ -S $state/docker.sock ]] &&
        guest_docker info --format '{{.ServerVersion}}' | grep -Eq '^[0-9]+\.[0-9]+'
}

# No arguments. Stop and reap our dockerd (which manages its own containerd).
guest_stop() {
    [[ -n $daemon_pid ]] || return 0
    local deadline=$((SECONDS + stop_seconds))
    kill -TERM "$daemon_pid" 2>/dev/null || :
    while kill -0 "$daemon_pid" 2>/dev/null && (( SECONDS < deadline )); do sleep 0.1; done
    if kill -0 "$daemon_pid" 2>/dev/null; then
        kill -KILL "$daemon_pid" 2>/dev/null || :
        deadline=$((SECONDS + 2))
        while kill -0 "$daemon_pid" 2>/dev/null; do
            if (( SECONDS >= deadline )); then
                printf 'b9r-dind: could not stop dockerd\n' >&2
                return 1
            fi
            sleep 0.1
        done
    fi
    wait "$daemon_pid" 2>/dev/null || :
    daemon_pid=
    rm -f -- "$state/docker.sock"
}

# $1: readiness result. Publish it only after the handshake or completed cleanup.
guest_result() {
    printf '%s\n' "$1" >"$state/result.tmp" && mv -f -- "$state/result.tmp" "$state/result"
}

# Args: optional dockerd flags (used by the existing isolated second-level diag).
# Stay alive once the attempt finishes, whether or not Docker stays up.
guest_start() {
    local reason="dockerd did not respond within ${ready_seconds}s"
    rm -rf -- "$state"
    mkdir -m 755 -- "$state"
    mkdir -m 700 -- "$state/client"
    printf '{}\n' >"$state/daemon.json"

    dockerd --config-file "$state/daemon.json" --host "unix://$state/docker.sock" \
        --pidfile "$state/dockerd.pid" "$@" >"$state/daemon.log" 2>&1 &
    daemon_pid=$!
    trap 'exit 143' TERM
    trap 'exit 130' INT
    trap 'guest_stop || :' EXIT

    local deadline=$((SECONDS + ready_seconds))
    while (( SECONDS < deadline )); do
        if ! kill -0 "$daemon_pid" 2>/dev/null; then
            reason='dockerd exited before becoming ready'
            break
        fi
        if timeout --kill-after=1s 2s "$0" probe; then
            guest_result ready
            wait "$daemon_pid" || :
            daemon_pid=
            rm -f -- "$state/docker.sock"
            reason='dockerd exited after becoming ready'
            break
        fi
        sleep 0.2
    done

    guest_stop
    printf '%s\n' "$reason" >"$state/reason"
    guest_result unavailable
    trap - EXIT INT TERM
    exec sleep infinity
}

# No arguments. Wait for the startup outcome. A transport/script failure is
# not an unavailable daemon. Recheck the same socket before reporting ready.
guest_status() {
    local deadline=$((SECONDS + ready_seconds + stop_seconds + 8)) result
    while (( SECONDS < deadline )); do
        if [[ -f $state/result ]]; then
            result=$(<"$state/result")
            case "$result" in
                ready)
                    if timeout --kill-after=1s 2s "$0" probe; then
                        printf 'ready\n'
                        return 0
                    fi ;;
                unavailable)
                    printf 'b9r-dind: %s\n' "$(<"$state/reason")" >&2
                    tail -n 40 -- "$state/daemon.log" >&2
                    printf 'unavailable\n'
                    return 0 ;;
            esac
        fi
        sleep 0.2
    done
    printf 'b9r-dind: no verified startup result before the deadline\n' >&2
    return 1
}

# Args: guest operation and arguments.
guest_main() {
    case "${1-}" in
        start) shift; guest_start "$@" ;;
        status) guest_status ;;
        probe) guest_probe ;;
        docker)
            shift
            [[ -f $state/result && $(<"$state/result") == ready && -S $state/docker.sock ]] ||
                { printf 'b9r-dind: inner Docker is unavailable\n' >&2; exit 1; }
            guest_docker "$@" ;;
        *) exit 2 ;;
    esac
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    set -euo pipefail
    guest_main "$@"
fi
