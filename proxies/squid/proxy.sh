#!/usr/bin/env bash
set -euo pipefail

source "$B9R_ROOT/lib/engines/$B9R_ENGINE.sh"

compose_file="$B9R_ROOT/proxies/squid/compose.yaml"
project=b9r-proxy-http
service=squid
image=b9r-proxy-http:3
policy_file="$B9R_ROOT/proxies/squid/config/allowlist-custom"

fail() { printf 'b9r: %s\n' "$*" >&2; return 1; }

proxy_build_image() {
    engine_compose_project '' "$compose_file" "$project" 900s build --pull "$service"
}

proxy_update_image() {
    proxy_seed_policy || return
    engine_compose_config '' "$compose_file" "$project" && proxy_build_image
}

proxy_seed_policy() {
    if [[ ! -e $policy_file ]]; then
        (umask 022
         set -o noclobber
         : >"$policy_file")
    fi
}

proxy_apply_policy() {
    local record id state owner compose_project compose_service
    proxy_seed_policy || return
    record=$(engine_proxy_inspect '' b9r-proxy-http) || fail 'unable to inspect managed Squid proxy' || return
    read -r id state owner compose_project compose_service <<<"$record"
    [[ $id =~ ^[0-9a-f]{64}$ && $owner == squid && $compose_project == "$project" && $compose_service == "$service" ]] || fail 'Squid container is not the owned managed proxy' || return
    [[ $state == running ]] || fail 'Squid container is not running' || return
    local output
    if ! output=$(engine_proxy_exec '' 10s "$id" normal /usr/sbin/squid-gnutls -f /etc/squid/squid.conf -k parse 2>&1); then
        printf '%s\n' "$output" >&2
        fail 'invalid Squid configuration; correct it and retry' || return
    fi
    engine_proxy_exec '' 10s "$id" normal /usr/sbin/squid-gnutls -f /etc/squid/squid.conf -k reconfigure ||
        fail 'Squid reload failed'
}

proxy_start() {
    proxy_seed_policy
    engine_prepare_proxy_network '' >/dev/null
    engine_compose_config '' "$compose_file" "$project"
    if ! engine_image_available "$image" 10s; then proxy_build_image; fi
    engine_compose_up '' "$compose_file" "$project" "$service" 30 || fail 'Squid service did not start within 30 seconds'
}

# Serialize Compose reconciliation in this checkout.
exec {lock_fd}<"$B9R_ROOT/proxies/squid"
flock -x "$lock_fd"
case "${1-}" in
    update) proxy_update_image ;;
    reload) proxy_apply_policy ;;
    '') proxy_start ;;
    *) fail 'invalid action'; exit 2 ;;
esac
