#!/usr/bin/env bash
set -euo pipefail

source "$B9R_ROOT/lib/engines/$B9R_ENGINE.sh"

compose_file="$B9R_ROOT/proxies/squid/compose.yaml"
project=b9r-proxy-http
service=squid
image=b9r-proxy-http:2
policy_file=${HOME:?}/.baibysitter/http-proxy.allowlist

fail() { printf 'b9r: %s\n' "$*" >&2; return 1; }

proxy_build_image() {
    engine_compose_project '' "$compose_file" "$project" 900s build --pull "$service"
}

proxy_update_image() {
    local domains
    proxy_seed_policy || return
    domains=$(proxy_policy_domains) || return
    export B9R_HTTP_PROXY_DOMAINS=$domains
    engine_compose_config '' "$compose_file" "$project" && proxy_build_image
}

proxy_seed_policy() {
    local dir=${policy_file%/*} stage
    mkdir -p -- "$dir"
    if [[ -e $policy_file || -L $policy_file ]]; then
        [[ -f $policy_file && ! -L $policy_file ]] || fail "HTTP proxy allowlist must be a regular file: $policy_file"
        return
    fi
    umask 077
    stage=$(mktemp -- "$dir/.http-proxy.allowlist.XXXXXXXX") || return
    printf '%s\n' debian.org google.de claude.ai >"$stage" || { rm -f -- "$stage"; return 1; }
    if ! ln -T -- "$stage" "$policy_file"; then rm -f -- "$stage"; [[ -f $policy_file && ! -L $policy_file ]]; fi
    rm -f -- "$stage"
}

proxy_policy_domains() {
    local line domains=
    while IFS= read -r line || [[ -n $line ]]; do
        [[ -z $line ]] && continue
        [[ $line =~ ^([A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?\.)*[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?$ && ! $line =~ ^[0-9]+(\.[0-9]+){3}$ ]] || {
            printf 'b9r: invalid HTTP proxy allowlist domain: %q\n' "$line" >&2
            return 1
        }
        [[ ${#line} -le 253 ]] || { printf 'b9r: HTTP proxy allowlist domain is too long.\n' >&2; return 1; }
        local IFS=.
        read -r -a labels <<<"${line,,}"
        local label
        for label in "${labels[@]}"; do
            (( ${#label} <= 63 )) || { printf 'b9r: HTTP proxy allowlist label is too long.\n' >&2; return 1; }
        done
        domains+=" ${line,,}"
        domains=${domains,,}
    done <"$policy_file"
    [[ -n $domains ]] || domains=' invalid'
    printf '%s\n' "${domains# }"
}

proxy_policy_text() {
    local domains
    domains=$(proxy_policy_domains) || return
    printf '%s\n' \
        'http_port 0.0.0.0:3128' \
        'acl Safe_ports port 80 443' \
        'acl CONNECT method CONNECT' \
        'acl SSL_ports port 443' \
        'http_access deny !Safe_ports' \
        'http_access deny CONNECT !SSL_ports'
    printf 'acl allowed_destination dstdomain'
    local domain
    for domain in $domains; do printf ' .%s' "$domain"; done
    printf '\n%s\n' \
        'http_access allow allowed_destination' \
        'http_access deny all' \
        'cache deny all' \
        'access_log stdio:/dev/stdout squid' \
        'cache_log /tmp/squid-cache.log' \
        'pid_filename /tmp/squid.pid' \
        'visible_hostname b9r-proxy-http' \
        'cache_effective_user _daemon_' \
        'shutdown_lifetime 0 seconds'
}

proxy_apply_policy() {
    local mode=${1:-reload} record id state owner compose_project compose_service
    proxy_seed_policy || return
    record=$(engine_proxy_inspect '' b9r-proxy-http) || fail 'unable to inspect managed Squid proxy' || return
    read -r id state owner compose_project compose_service <<<"$record"
    [[ $id =~ ^[0-9a-f]{64}$ && $owner == squid && $compose_project == "$project" && $compose_service == "$service" ]] || fail 'Squid container is not the owned managed proxy' || return
    [[ $state == running ]] || fail 'managed Squid proxy is not running' || return
    local conf
    conf=$(proxy_policy_text) || return
    printf '%s\n' "$conf" | engine_proxy_exec '' 30s "$id" root-stdin /bin/bash -c 'cat > /var/lib/b9r-squid/squid.conf && squid -f /var/lib/b9r-squid/squid.conf -k reconfigure' || {
        printf 'b9r: Squid rejected or could not apply the allowlist; correct %s and run b9r http-proxy reload.\n' "$policy_file" >&2
        return 1
    }
}

proxy_start() {
    local domains
    proxy_seed_policy
    domains=$(proxy_policy_domains) || return
    export B9R_HTTP_PROXY_DOMAINS=$domains
    engine_prepare_proxy_network '' >/dev/null
    engine_compose_config '' "$compose_file" "$project"
    if ! engine_image_available "$image" 10s; then proxy_build_image; fi
    engine_compose_up '' "$compose_file" "$project" "$service" 30 || fail 'Squid service did not start within 30 seconds'
    proxy_apply_policy
}

case "${1-}" in
    update) proxy_update_image ;;
    reload) proxy_apply_policy ;;
    '') proxy_start ;;
    *) fail 'invalid action'; exit 2 ;;
esac
