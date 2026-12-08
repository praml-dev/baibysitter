#!/usr/bin/env bash

b9r_load_config() {
    local config=$1 defaults=(docker sysbox)
    if [[ -e $config || -L $config ]]; then
        # Read the defaults in a subshell so a local config cannot replace an
        # already-set value in the caller, even if it assigns unconditionally.
        mapfile -d '' -t defaults < <(
            source "$config" >&2 || exit
            printf '%s\0%s\0' "${B9R_ENGINE-docker}" "${B9R_RUNTIME-sysbox}"
        )
        if (( ${#defaults[@]} != 2 )); then
            printf 'b9r: unable to read %s\n' "$config" >&2
            return 1
        fi
    fi
    export B9R_ENGINE="${B9R_ENGINE-${defaults[0]}}" B9R_RUNTIME="${B9R_RUNTIME-${defaults[1]}}"
}

b9r_validate_backend() {
    case "$1/$2" in
        docker/sysbox|docker/gvisor) return 0 ;;
        *)
            printf 'b9r: unsupported engine/runtime %q + %q. Use docker/sysbox or experimental docker/gvisor.\n' "$1" "$2" >&2
            return 2 ;;
    esac
}

b9r_save_config() (
    local config=$1 stage
    if [[ -e $config || -L $config ]]; then
        printf 'Kept existing %s\n' "$config"
        return
    fi
    umask 077
    stage=$(mktemp -- "${config%/*}/.config.sh.XXXXXXXX") || return
    trap 'rm -f -- "$stage"' EXIT
    printf '# Baibysitter host defaults. Values already set in the environment take precedence.\n' >"$stage" &&
        printf 'export B9R_ENGINE="${B9R_ENGINE-%s}"\n' "$B9R_ENGINE" >>"$stage" &&
        printf 'export B9R_RUNTIME="${B9R_RUNTIME-%s}"\n' "$B9R_RUNTIME" >>"$stage" || return
    if ln -T -- "$stage" "$config"; then
        printf 'Wrote %s\n' "$config"
    else
        printf 'b9r: could not create %s. Any existing file was preserved.\n' "$config" >&2
        return 1
    fi
)
