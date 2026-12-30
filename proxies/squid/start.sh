#!/usr/bin/env bash
set -euo pipefail

: "${B9R_HTTP_PROXY_DOMAINS:?managed host policy was not supplied}"
config=/var/lib/b9r-squid/squid.conf
if [[ ! -e $config ]]; then
{
    printf '%s\n' \
        'http_port 0.0.0.0:3128' \
        'acl Safe_ports port 80 443' \
        'acl CONNECT method CONNECT' \
        'acl SSL_ports port 443' \
        'http_access deny !Safe_ports' \
        'http_access deny CONNECT !SSL_ports'
    printf 'acl allowed_destination dstdomain'
    for domain in $B9R_HTTP_PROXY_DOMAINS; do printf ' .%s' "$domain"; done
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
} >"$config"
fi
exec squid -N -f "$config"
