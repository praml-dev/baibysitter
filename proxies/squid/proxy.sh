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

proxy_seed_policy() (
    local dir=${policy_file%/*} stage
    umask 077
    mkdir -p -- "$dir" || return
    if [[ -e $policy_file || -L $policy_file ]]; then
        [[ -f $policy_file && ! -L $policy_file ]] || fail "HTTP proxy allowlist must be a regular file: $policy_file"
        return
    fi
    stage=$(mktemp -- "$dir/.http-proxy.allowlist.XXXXXXXX") || return
    trap 'rm -f -- "$stage"' EXIT
    printf '%s\n' debian.org google.de claude.ai >"$stage" || return
    ln -T -- "$stage" "$policy_file" || [[ -f $policy_file && ! -L $policy_file ]]
)

proxy_policy_domains() {
    local LC_ALL=C line domains=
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
    done <"$policy_file"
    printf '%s\n' "${domains# }"
}

proxy_apply_policy() {
    local record id state owner compose_project compose_service domains
    proxy_seed_policy || return
    record=$(engine_proxy_inspect '' b9r-proxy-http) || fail 'unable to inspect managed Squid proxy' || return
    read -r id state owner compose_project compose_service <<<"$record"
    [[ $id =~ ^[0-9a-f]{64}$ && $owner == squid && $compose_project == "$project" && $compose_service == "$service" ]] || fail 'Squid container is not the owned managed proxy' || return
    [[ $state == running ]] || fail 'managed Squid proxy is not running' || return
    domains=$(proxy_policy_domains) || return
    printf '%s\n' "$domains" | engine_proxy_exec '' 30s "$id" stdin /usr/local/bin/b9r-squid reload || {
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
}

# Serialize Compose reconciliation and policy writes in this checkout.
exec {lock_fd}<"$B9R_ROOT/proxies/squid"
flock -x "$lock_fd"
case "${1-}" in
    update) proxy_update_image ;;
    reload) proxy_apply_policy ;;
    '') proxy_start ;;
    *) fail 'invalid action'; exit 2 ;;
esac
