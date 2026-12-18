#!/usr/bin/env bash
# Helpers for publishing CLIProxyAPI on local system Docker.

# No arguments. Sets proxy_publish_loopback=true only for local system Docker.
# Localhost port publishing is restricted to Docker 28+, which fixes LAN access
# to loopback-published ports.
loopback_prepare_publish() {
    local endpoint context version major
    proxy_publish_loopback=false
    if [[ -n ${DOCKER_CONTEXT-} || -z ${DOCKER_HOST-} ]]; then
        context=$(proxy_engine 10s context show) || return
        endpoint=$(proxy_engine 10s context inspect --format '{{.Endpoints.docker.Host}}' "$context") || return
    else
        endpoint=$DOCKER_HOST
    fi
    case "$endpoint" in
        unix:///var/run/docker.sock|unix:///run/docker.sock) ;;
        *) return 0 ;;
    esac
    version=$(proxy_engine 10s version --format '{{.Server.Version}}') || return
    [[ $version =~ ^([0-9]+)\.([0-9]+)(\.|$) ]] || {
        proxy_error 'could not determine the Docker server version for localhost port publishing'
        return
    }
    major=${BASH_REMATCH[1]}
    if (( major < 28 )); then
        proxy_error 'localhost port publishing requires Docker 28 or newer to prevent access from the local network'
        return
    fi
    proxy_publish_loopback=true
}

# No arguments. Refuses a localhost port conflict before replacing/creating a proxy.
loopback_require_free_port() {
    if timeout --foreground 2s bash -c ': </dev/tcp/127.0.0.1/8317' 2>/dev/null; then
        proxy_error '127.0.0.1:8317 is already in use; no container was replaced'
        return
    fi
}
