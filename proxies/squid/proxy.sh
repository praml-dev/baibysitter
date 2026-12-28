#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "${BASH_SOURCE[0]%/*}/../.." && pwd)
source "$root/lib/defaults.sh"
source "$root/lib/engines/docker.sh"
name=b9r-proxy-http
label=dev.baibysitter.proxy=squid
image=b9r-proxy-http:1

fail() { printf 'b9r: %s: %s\n' "$name" "$*" >&2; return 1; }
engine_cli_args ''
engine=("${engine_cli[@]}")

# Refuse to alter a same-named foreign container. Otherwise start or build
# the managed proxy idempotently; errors remain visible to the caller.
proxy_update_image() {
    "${engine[@]}" image build --pull --tag "$image" "$root/proxies/squid"
}

proxy_start() {
    local details names id owner
    if details=$(timeout --foreground --kill-after=5s 10s "${engine[@]}" container inspect \
        --format '{{.Id}} {{.State.Status}} {{index .Config.Labels "dev.baibysitter.proxy"}}' "$name" 2>/dev/null); then
        read -r id state owner <<<"$details"
        [[ $owner == squid ]] || { fail 'container name is already in use'; return; }
        if [[ $state != running ]]; then "${engine[@]}" container start "$id" >/dev/null; fi
    else
        names=$(timeout --foreground --kill-after=5s 10s "${engine[@]}" container ls --all --format '{{.Names}}') || return
        grep -Fxq "$name" <<<"$names" && { fail 'could not inspect existing container'; return; }
        "${engine[@]}" image inspect "$image" >/dev/null 2>&1 ||
            "${engine[@]}" image build --tag "$image" "$root/proxies/squid"
        engine_prepare_proxy_network '' >/dev/null
        id=$("${engine[@]}" container create --name "$name" --label "$label" --restart unless-stopped \
            --network name=b9r-internet-bridge,gw-priority=1 --network b9r-workspaces \
            --sysctl net.ipv4.ip_forward=0 "$image")
        "${engine[@]}" container start "$id" >/dev/null
    fi
    local services
    for _ in {1..20}; do
        if services=$("${engine[@]}" container exec "$name" /usr/bin/pebble services squid 2>&1) &&
            awk '$1 == "squid" && $3 == "active" { active=1 } END { exit !active }' <<<"$services"; then
            return 0
        fi
        sleep 1
    done
    [[ -z ${services:-} ]] || printf '%s\n' "$services" >&2
    fail 'Squid service did not become active'
}

case "${1-}" in
    update) proxy_update_image ;;
    '') proxy_start ;;
    *) fail 'invalid action'; exit 2 ;;
esac
