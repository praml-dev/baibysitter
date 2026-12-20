#!/usr/bin/env bash

# Helpers for per-engine, per-volume management credentials. The caller sets
# $engine and $proxy_volume before sourcing this file.

proxy_credential_error() {
    printf 'b9r: proxy credentials: %s\n' "$*" >&2
    return 1
}

# Establishes a private state directory for the selected engine target. The
# daemon/storage identity is hashed before it becomes part of a path.
proxy_credential_state_open() {
    local target digest uid mode
    case "$engine" in
        docker)
            target=$(proxy_engine 10s context inspect --format '{{.Endpoints.docker.Host}}') ||
                { proxy_credential_error 'could not identify the selected Docker endpoint'; return; } ;;
        podman)
            target=$(proxy_engine 10s info --format '{{.Host.RemoteSocket.Path}}|{{.Store.GraphRoot}}|{{.Host.ID}}') ||
                { proxy_credential_error 'could not identify the selected Podman storage'; return; } ;;
    esac
    [[ -n $target ]] || { proxy_credential_error 'engine target identity was empty'; return; }
    digest=$(printf '%s\n%s\n%s\n' "$engine" "$target" "$proxy_volume" | sha256sum) || return
    digest=${digest%% *}
    [[ $digest =~ ^[0-9a-f]{64}$ ]] || { proxy_credential_error 'could not hash engine target identity'; return; }

    local state_home=${XDG_STATE_HOME:-$HOME/.local/state}
    proxy_credential_root=$state_home/baibysitter/proxy
    proxy_credential_dir=$proxy_credential_root/$digest
    [[ ! -L $state_home && ! -L $state_home/baibysitter && ! -L $proxy_credential_root &&
        ! -L $proxy_credential_dir ]] || { proxy_credential_error 'credential state path contains a symbolic link'; return; }
    mkdir -p -- "$proxy_credential_dir" || return
    chmod 700 -- "$proxy_credential_root" "$proxy_credential_dir" || return
    uid=$(id -u) || return
    read -r mode uid < <(stat -c '%a %u' -- "$proxy_credential_dir") || return
    [[ $uid == "$(id -u)" && $mode == 700 ]] ||
        { proxy_credential_error 'credential state directory must be owned by this user with mode 0700'; return; }
    proxy_credential_password=$proxy_credential_dir/management-password
    proxy_credential_api_key=$proxy_credential_dir/inference-api-key
    proxy_credential_state=$proxy_credential_dir/initialization-state
    proxy_credential_volume=$proxy_credential_dir/volume-fingerprint
    exec {proxy_credential_lock_fd}>"$proxy_credential_dir/.lock" || return
    chmod 600 -- "$proxy_credential_dir/.lock" || return
    flock -x "$proxy_credential_lock_fd" || return
}

# Reads the engine volume identity and refuses to reuse state for a different
# volume that happens to have the same configured name.
proxy_credential_check_volume() {
    local fingerprint recorded
    fingerprint=$(proxy_engine 10s volume inspect --format '{{.CreatedAt}}|{{.Mountpoint}}' "$proxy_volume") || return
    [[ -n $fingerprint && $fingerprint != '|' ]] ||
        { proxy_credential_error 'could not identify the proxy volume'; return; }
    if [[ -f $proxy_credential_volume ]]; then
        recorded=$(<"$proxy_credential_volume")
        [[ $recorded == "$fingerprint" ]] ||
            { proxy_credential_error 'the proxy volume changed; refusing to reuse or replace its credentials'; return; }
    elif [[ -f $proxy_credential_state ]]; then
        proxy_write_private_text "$proxy_credential_volume" "$fingerprint" || return
    fi
    proxy_credential_volume_fingerprint=$fingerprint
}

# Atomically writes a fixed-text marker or volume fingerprint with private mode.
proxy_write_private_text() {
    local path=$1 text=$2 stage
    stage=$(mktemp "${path}.XXXXXXXX") || return
    if ! (umask 077; printf '%s\n' "$text" >"$stage") || ! chmod 600 -- "$stage" || ! mv -fT -- "$stage" "$path"; then
        rm -f -- "$stage"
        proxy_credential_error "could not securely write $path"
        return 1
    fi
}

# Creates fresh independent secrets only for an absent, managed proxy volume.
# Atomic private files make an interrupted first setup retryable.
proxy_credential_begin() {
    local stage
    if [[ -e $proxy_credential_state ]]; then
        [[ ! -L $proxy_credential_state && -f $proxy_credential_password &&
            -f $proxy_credential_api_key ]] ||
            { proxy_credential_error 'incomplete first-run credential state; refusing to regenerate it'; return; }
        chmod 600 -- "$proxy_credential_password" "$proxy_credential_api_key" || return
        return 0
    fi
    for stage in "$proxy_credential_password" "$proxy_credential_api_key"; do
        if [[ -L $stage ]]; then
            proxy_credential_error 'unexpected symbolic link in credential state'
            return
        fi
        if [[ -e $stage ]]; then
            [[ -f $stage && $(wc -c <"$stage") -eq 64 &&
                $(LC_ALL=C grep -Ec '^[0-9a-f]{64}$' "$stage") -eq 1 ]] ||
                { proxy_credential_error 'incomplete first-run credential file'; return; }
            chmod 600 -- "$stage" || return
            continue
        fi
        local temporary
        temporary=$(mktemp "${stage}.XXXXXXXX") || return
        if ! (umask 077; od -An -N32 -tx1 /dev/urandom | tr -d '[:space:]' >"$temporary") ||
            [[ $(wc -c <"$temporary") -ne 64 ]] || ! chmod 600 -- "$temporary" ||
            ! mv -nT -- "$temporary" "$stage"; then
            rm -f -- "$temporary"
            proxy_credential_error 'could not generate a strong first-run credential'
            return 1
        fi
    done
    proxy_write_private_text "$proxy_credential_state" pending
}

# Returns the non-secret setup category used to preserve the existing explicit
# rotation path without prompting on a fresh install.
proxy_credential_setup_mode() {
    local owner
    proxy_credential_state_open || return
    proxy_inspect || return
    if [[ $proxy_state != missing ]]; then
        if [[ -f $proxy_credential_state ]]; then printf 'generated\n'; else printf 'existing\n'; fi
        return
    fi
    if owner=$(proxy_engine 10s volume inspect --format "$proxy_label_format" "$proxy_volume" 2>/dev/null); then
        [[ $owner == cliproxyapi ]] || { proxy_credential_error "volume $proxy_volume is already in use"; return; }
        if [[ -f $proxy_credential_state ]]; then printf 'generated\n'; else printf 'existing\n'; fi
    else
        printf 'fresh\n'
    fi
}
