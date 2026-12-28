#!/usr/bin/env bash

# Default runtime for the supported engine.
b9r_default_runtime() { printf '%s\n' sysbox; }

# $1: config file path; the file need not exist.
# Exports B9R_ENGINE and B9R_RUNTIME; set environment values take precedence.
# Returns 1 if the existing config cannot be loaded.
b9r_load_config() {
    local config=$1 defaults=(docker '' '')
    if [[ -e $config || -L $config ]]; then
        # The local file supplies defaults while the caller keeps its environment.
        mapfile -d '' -t defaults < <(
            source "$config" >&2 || exit
            printf '%s\0%s\0%s\0' "${B9R_ENGINE-docker}" "${B9R_RUNTIME+x}" "${B9R_RUNTIME-}"
        )
        if (( ${#defaults[@]} != 3 )); then
            printf 'b9r: unable to read %s\n' "$config" >&2
            return 1
        fi
    fi
    B9R_ENGINE=${B9R_ENGINE-${defaults[0]}}
    if [[ ! ${B9R_RUNTIME+x} ]]; then
        if [[ ${defaults[1]} == x ]]; then
            B9R_RUNTIME=${defaults[2]}
        else
            B9R_RUNTIME=$(b9r_default_runtime "$B9R_ENGINE")
        fi
    fi
    export B9R_ENGINE B9R_RUNTIME
}

# $1: engine. Reject unsupported backends before touching any resources.
b9r_validate_engine() {
    case "$1" in
        docker) return 0 ;;
        podman) printf 'b9r: unsupported engine Podman; support is paused. Select B9R_ENGINE=docker in your environment or config.sh.\n' >&2 ;;
        *) printf 'b9r: unsupported engine %q; select Docker.\n' "$1" >&2 ;;
    esac
    return 2
}

# $1: engine; $2: runtime. Returns 0 for a supported pair, 1 otherwise.
b9r_backend_supported() {
    case "$1/$2" in
        docker/sysbox|docker/gvisor|docker/builtin) return 0 ;;
        *) return 1 ;;
    esac
}

# $1: engine; $2: runtime. Returns 0 for a supported pair or reports the
# unsupported pair on stderr and returns 2.
b9r_validate_backend() {
    b9r_validate_engine "$1" || return
    if ! b9r_backend_supported "$1" "$2"; then
        printf 'b9r: unsupported engine/runtime %q + %q. Docker supports sysbox, gvisor (experimental), and builtin.\n' "$1" "$2" >&2
        return 2
    fi
}

# $1: engine default; $2: runtime default. Prints the generated config.
b9r_config_text() {
    printf '# Baibysitter host defaults. Values already set in the environment take precedence.\n'
    printf 'export B9R_ENGINE="${B9R_ENGINE-%s}"\n' "$1"
    printf 'export B9R_RUNTIME="${B9R_RUNTIME-%s}"\n' "$2"
}

# $1: config path; $2: engine default; $3: runtime default. Returns 0 if the
# path is a regular non-symlink file and matches the generated config exactly.
b9r_config_matches() {
    [[ -f $1 && ! -L $1 ]] && cmp -s -- "$1" <(b9r_config_text "$2" "$3")
}

# $1: config path; optional $2 and $3: previous engine and runtime defaults.
# Writes the current B9R_ENGINE/B9R_RUNTIME defaults to a new file, or replaces
# an exact match for the previous defaults. Keeping an existing file is success.
b9r_save_config() (
    local config=$1 previous_engine=${2-} previous_runtime=${3-} stage update=false
    if [[ -e $config || -L $config ]]; then
        if [[ -z $previous_engine ]] || ! b9r_config_matches "$config" "$previous_engine" "$previous_runtime"; then
            printf 'Kept existing %s\n' "$config"
            return
        fi
        update=true
    fi
    umask 077
    stage=$(mktemp -- "${config%/*}/.config.sh.XXXXXXXX") || return
    trap 'rm -f -- "$stage"' EXIT
    b9r_config_text "$B9R_ENGINE" "$B9R_RUNTIME" >"$stage" || return
    if [[ $update == true ]]; then
        b9r_config_matches "$config" "$previous_engine" "$previous_runtime" &&
            mv -T -- "$stage" "$config" || return
    else
        ln -T -- "$stage" "$config" || return
    fi
    printf 'Wrote %s\n' "$config"
)
