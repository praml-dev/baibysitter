#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
source "$root/proxies/cliproxyapi/loopback.sh"
MOCK_LOG=$(mktemp)
MOCK_ERROR=$(mktemp)
trap 'rm -f -- "$MOCK_LOG" "$MOCK_ERROR"' EXIT
proxy_name=b9r-proxy-llm
proxy_error() { printf 'b9r: %s: %s\n' "$proxy_name" "$*" >&2; return 1; }
MOCK_ENDPOINT=unix:///var/run/docker.sock
MOCK_VERSION=29.1.3
MOCK_PORT_BUSY=1
proxy_engine() {
    local duration=$1
    shift
    printf '%s %s\n' "$duration" "$*" >>"$MOCK_LOG"
    case "$*" in
        'context show') printf 'default\n' ;;
        'context inspect'*) printf '%s\n' "$MOCK_ENDPOINT" ;;
        'version --format'*) printf '%s\n' "$MOCK_VERSION" ;;
        *) return 99 ;;
    esac
}
timeout() { return "$MOCK_PORT_BUSY"; }

loopback_prepare_publish
test "$proxy_publish_loopback" = true
MOCK_VERSION=28.0.0
loopback_prepare_publish
test "$proxy_publish_loopback" = true
MOCK_VERSION=27.9.9
if loopback_prepare_publish >"$MOCK_ERROR" 2>&1; then
    printf 'Docker 27 was incorrectly accepted.\n' >&2
    exit 1
fi
grep -q 'Docker 28 or newer' "$MOCK_ERROR"

MOCK_ENDPOINT=ssh://docker.example
MOCK_VERSION=20.10.0
loopback_prepare_publish
test "$proxy_publish_loopback" = false

MOCK_ENDPOINT=unix:///var/run/docker.sock
MOCK_PORT_BUSY=0
if loopback_require_free_port >"$MOCK_ERROR" 2>&1; then
    printf 'A busy localhost port was incorrectly accepted.\n' >&2
    exit 1
fi
grep -q 'already in use' "$MOCK_ERROR"
MOCK_PORT_BUSY=1
loopback_require_free_port

printf 'Loopback Docker publication checks passed.\n'
