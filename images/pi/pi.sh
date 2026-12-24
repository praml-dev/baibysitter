#!/bin/sh
# Use the stock Pi CLI with an isolated, credential-free workspace profile.
set -eu
case "$#:${1-}" in
    1:-v|1:--version|1:-h|1:--help) exec /usr/local/bin/pi-upstream "$@" ;;
esac
export PI_CODING_AGENT_DIR="$HOME/.b9r/pi"
umask 077
mkdir -p "$PI_CODING_AGENT_DIR"
settings="$PI_CODING_AGENT_DIR/settings.json"
if [ ! -e "$settings" ] && [ ! -L "$settings" ]; then
    (set -C; cat /opt/b9r-pi/settings.json >"$settings")
fi
if [ ! -e "$PI_CODING_AGENT_DIR/npm" ] && [ ! -L "$PI_CODING_AGENT_DIR/npm" ]; then
    cp -R /opt/b9r-pi/upstream/npm "$PI_CODING_AGENT_DIR/npm"
fi
exec /usr/local/bin/pi-upstream --extension /opt/b9r-pi/proxy.mjs --models 'b9r-proxy/**' "$@"
