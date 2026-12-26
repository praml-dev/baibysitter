#!/usr/bin/env bash
set -euo pipefail
unset B9R_LLM_API_KEY PI_CODING_AGENT_DIR

key_file=/etc/b9r/inference-key
if [[ -f $key_file && ! -L $key_file && $(stat -c '%u:%a' -- "$key_file" 2>/dev/null) == "$(id -u):600" ]]; then
    key=$(<"$key_file")
    if [[ $key =~ ^[A-Za-z0-9._~+/-]+={0,2}$ ]]; then
        export B9R_LLM_API_KEY=$key
        unset key
        export PI_CODING_AGENT_DIR="$HOME/.b9r/pi"
        old_umask=$(umask)
        umask 077
        if ! { mkdir -p -- "$PI_CODING_AGENT_DIR" && chmod 700 -- "$PI_CODING_AGENT_DIR" &&
            flock -x "$PI_CODING_AGENT_DIR/.provision.lock" node /usr/local/bin/b9r-pi-provision.mjs; }; then
            printf '%s\n' 'b9r shell: could not refresh Pi proxy models; shell remains available.' >&2
        fi
        umask "$old_umask"
    fi
fi

cd -- "$HOME"
exec /bin/bash -i
