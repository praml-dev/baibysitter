#!/bin/sh
set -efu

# The upstream image runs as _daemon_ and owns this directory.
config=/var/spool/squid/b9r.conf

# Input is normalized, space-separated domain data from the host launcher.
write_config() {
    # Word splitting is intentional; pathname expansion is disabled above.
    set -- $1
    {
        printf '%s\n' 'http_port 0.0.0.0:3128'
        if [ "$#" -gt 0 ]; then
            # Match only the requested DNS name, without reverse DNS for IPs.
            printf 'acl allowed_destination dstdomain -n'
            for domain; do printf ' .%s' "$domain"; done
            printf '\n%s\n' 'http_access allow allowed_destination'
        fi
        printf '%s\n' \
            'http_access deny all' \
            'cache deny all' \
            'access_log stdio:/dev/stdout squid' \
            'cache_log /tmp/squid-cache.log' \
            'pid_filename /tmp/squid.pid' \
            'visible_hostname b9r-proxy-http' \
            'shutdown_lifetime 0 seconds'
    } >"$config"
}

case "${1-}" in
    '')
        if [ ! -e "$config" ]; then
            write_config "${B9R_HTTP_PROXY_DOMAINS?managed host policy was not supplied}"
        fi
        exec /usr/sbin/squid-gnutls -N -f "$config" ;;
    reload)
        IFS= read -r domains
        write_config "$domains"
        exec /usr/sbin/squid-gnutls -f "$config" -k reconfigure ;;
    *) exit 2 ;;
esac
