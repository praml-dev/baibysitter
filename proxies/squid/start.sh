#!/bin/sh
set -efu

# The upstream image runs as _daemon_ and owns this directory.
config=/var/spool/squid/b9r.conf

# Keep the operator's data separate from Squid configuration directives.
write_config() {
    allowlist=${config%/*}/http-proxy.allowlist
    while IFS= read -r domain || [ -n "$domain" ]; do
        case "$domain" in
            ''|\#*) continue ;;
            *) printf '.%s\n' "${domain#.}" ;;
        esac
    done >"$allowlist"
    {
        printf '%s\n' 'http_port 0.0.0.0:3128'
        if [ -s "$allowlist" ]; then
            # A leading dot matches the apex and subdomains; never reverse-resolve IPs.
            printf '%s\n' \
                'acl literal_destination dstdom_regex -n ^[0-9.]+$ :' \
                'http_access deny literal_destination' \
                "acl allowed_destination dstdomain -n \"$allowlist\"" \
                'http_access allow allowed_destination'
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
            printf '%s\n' "${B9R_HTTP_PROXY_DOMAINS?managed host policy was not supplied}" | write_config
        fi
        exec /usr/sbin/squid-gnutls -N -f "$config" ;;
    reload)
        write_config
        exec /usr/sbin/squid-gnutls -f "$config" -k reconfigure ;;
    *) exit 2 ;;
esac
