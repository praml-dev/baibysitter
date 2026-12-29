#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "${BASH_SOURCE[0]%/*}/../.." && pwd)
source "$root/lib/defaults.sh"
source "$root/lib/engines/docker.sh"
source "$root/lib/engines/docker-compose.sh"

compose_file="$root/proxies/squid/compose.yaml"
project=b9r-proxy-http
service=squid
image=b9r-proxy-http:1

fail() { printf 'b9r: %s\n' "$*" >&2; return 1; }

proxy_build_image() {
    engine_compose_project '' "$compose_file" "$project" 900s build --pull "$service"
}

proxy_update_image() {
    engine_compose_config '' "$compose_file" "$project" &&
        proxy_build_image
}

proxy_start() {
    engine_prepare_proxy_network '' >/dev/null
    engine_compose_config '' "$compose_file" "$project"
    if ! engine_image_available "$image" 10s; then
        proxy_build_image
    fi
    if ! engine_compose_up '' "$compose_file" "$project" "$service" 30; then
        fail 'Squid service did not become healthy within 30 seconds'
    fi
}

case "${1-}" in
    update) proxy_update_image ;;
    '') proxy_start ;;
    *) fail 'invalid action'; exit 2 ;;
esac
