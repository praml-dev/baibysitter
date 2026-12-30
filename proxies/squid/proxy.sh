#!/usr/bin/env bash
set -euo pipefail

source "$B9R_ROOT/lib/engines/$B9R_ENGINE.sh"

compose_file="$B9R_ROOT/proxies/squid/compose.yaml"
project=b9r-proxy-http
service=squid
policy_file="$B9R_ROOT/proxies/squid/config/allowlist-custom"

fail() { printf 'b9r: %s\n' "$*" >&2; return 1; }

proxy_update_image() {
    proxy_seed_policy || return
    engine_compose_config '' "$compose_file" "$project" &&
        engine_compose_project '' "$compose_file" "$project" 900s pull "$service"
}

proxy_seed_policy() {
    if [[ ! -e $policy_file ]]; then
        (umask 022
         set -o noclobber
         : >"$policy_file")
    fi
}

proxy_apply_policy() {
    local record id state owner compose_project compose_service names
    proxy_seed_policy || return
    if ! record=$(engine_proxy_inspect '' "$project" 2>/dev/null); then
        if [[ ${1-} == if-running ]] && names=$(engine_proxy_names '') &&
            ! grep -Fxq "$project" <<<"$names"; then
            return 0
        fi
        fail 'unable to inspect managed Squid proxy' || return
    fi
    read -r id state owner compose_project compose_service <<<"$record"
    [[ $id =~ ^[0-9a-f]{64}$ && $owner == squid && $compose_project == "$project" && $compose_service == "$service" ]] || fail 'Squid container is not the owned managed proxy' || return
    if [[ $state != running ]]; then
        [[ ${1-} == if-running ]] && return 0
        fail 'Squid container is not running' || return
    fi
    engine_proxy_exec '' 10s "$id" normal /usr/sbin/squid-gnutls -f /etc/squid/squid.conf -k reconfigure ||
        fail 'Squid reload failed'
}

proxy_list_policy() {
    printf '%s\n' 'Default:'
    cat "$B9R_ROOT/proxies/squid/config/allowlist-default"
    printf '%s\n' 'Custom:'
    if [[ -e $policy_file ]]; then cat "$policy_file"; fi
}

proxy_edit_policy() (
    local action=$1 staged
    shift
    proxy_seed_policy
    staged=$(mktemp "${policy_file}.XXXXXX")
    trap 'rm -f -- "$staged"' EXIT
    # Match the domain token, preserving all other lines (including comments).
    awk -v action="$action" '
        BEGIN {
            for (i = 1; i < ARGC - 1; i++) {
                requested[i] = ARGV[i]
                wanted[ARGV[i]] = 1
                delete ARGV[i]
                count++
            }
        }
        action == "del" && ($1 in wanted) { next }
        { seen[$1] = 1; print }
        END {
            if (action == "add")
                for (i = 1; i <= count; i++)
                    if (!(requested[i] in seen)) {
                        print requested[i]
                        seen[requested[i]] = 1
                    }
        }
    ' "$@" "$policy_file" >"$staged"
    if ! cmp -s "$staged" "$policy_file"; then
        chmod --reference="$policy_file" "$staged"
        mv -fT -- "$staged" "$policy_file"
    fi
    proxy_apply_policy if-running
)

proxy_start() {
    proxy_seed_policy
    engine_prepare_proxy_network '' >/dev/null
    engine_compose_config '' "$compose_file" "$project"
    engine_compose_up '' "$compose_file" "$project" "$service" 30 || fail 'Squid service did not start within 30 seconds'
}

# Serialize Compose reconciliation in this checkout.
exec {lock_fd}<"$B9R_ROOT/proxies/squid"
flock -x "$lock_fd"
case "${1-}" in
    update) proxy_update_image ;;
    reload) proxy_apply_policy ;;
    list) proxy_list_policy ;;
    add|del) proxy_edit_policy "$@" ;;
    '') proxy_start ;;
    *) fail 'invalid action'; exit 2 ;;
esac
