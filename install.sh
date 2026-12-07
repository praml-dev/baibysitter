#!/usr/bin/env bash

# The final call keeps a truncated curl stream from starting the installation.
b9r_install() (
    set -euo pipefail

    fail() { printf 'b9r: %s\n' "$*" >&2; exit 1; }

    local mode=${1:---install}
    case "$mode" in
        --install|--update|--check) ;;
        *) fail "usage: install.sh [--install|--update|--check]" ;;
    esac
    [[ $# -le 1 ]] || fail "expected at most one argument"
    if [[ $mode == --check ]]; then
        [[ -t 0 && -t 1 && ${B9R_UPDATE_MODE:-prompt} != disabled ]] || exit 0
    fi
    [[ $OSTYPE == linux* ]] || fail "b9r currently supports Linux and WSL"
    [[ $EUID -ne 0 ]] || fail "run the installer as your regular user"
    : "${HOME:?HOME must point to your home directory}"
    umask 077

    local bin_dir="$HOME/.local/bin" target candidate lock_fd
    local arch asset base_url=https://github.com/praml-dev/baibysitter/releases/latest/download
    local marker=baibysitter-managed-cli
    case "$(uname -m)" in
        x86_64) arch=amd64 ;;
        aarch64|arm64) arch=arm64 ;;
        *) fail "unsupported architecture: $(uname -m)" ;;
    esac
    asset="b9r-linux-$arch"
    target="$bin_dir/b9r"

    mkdir -p -- "$bin_dir"
    exec {lock_fd}>>"$bin_dir/.b9r-install.lock"
    flock -w 10 "$lock_fd" || fail "another installation is in progress"

    if [[ -e $target || -L $target ]]; then
        [[ ! -L $target && -f $target && -O $target ]] &&
            grep -aFq -- "$marker" "$target" ||
            fail "$target exists and is not a user-owned b9r installation"
    elif [[ $mode != --install ]]; then
        fail "no b9r installation at $target"
    fi

    if [[ $mode == --check ]]; then
        local cache_dir="${XDG_CACHE_HOME:-$HOME/.cache}/b9r" today last_check=
        case "${B9R_UPDATE_MODE:-prompt}" in
            prompt|auto) ;;
            *) fail "B9R_UPDATE_MODE must be prompt, auto, or disabled" ;;
        esac
        today=$(date -u +%F)
        mkdir -p -- "$cache_dir"
        if [[ -f $cache_dir/update-day ]]; then
            IFS= read -r last_check <"$cache_dir/update-day" || :
        fi
        [[ $last_check != "$today" ]] || exit 0
        printf '%s\n' "$today" >"$cache_dir/update-day"
    fi

    local checksum installed_checksum
    checksum=$(curl -q --proto '=https' --proto-redir '=https' -fsSL \
        --connect-timeout 5 --max-time 20 "$base_url/$asset.sha256") ||
        fail "could not fetch a published b9r release for $arch"
    [[ $checksum =~ ^[0-9a-f]{64}$ ]] || fail "invalid release checksum"

    installed_checksum=
    if [[ -x $target ]]; then
        installed_checksum=$(sha256sum <"$target")
        installed_checksum=${installed_checksum%% *}
    fi
    if [[ $installed_checksum == "$checksum" ]]; then
        if [[ $mode != --check ]]; then
            printf 'b9r is already up to date.\n'
        fi
    else
        if [[ $mode == --check && ${B9R_UPDATE_MODE:-prompt} == prompt ]]; then
            local answer
            printf 'A b9r update is available. Install it now? [y/N] ' >&2
            read -r answer || exit 0
            [[ $answer == [yY] || $answer == [yY][eE][sS] ]] || exit 0
        fi

        candidate=$(mktemp -- "$bin_dir/.b9r.XXXXXXXX")
        trap 'rm -f -- "$candidate"' EXIT
        trap 'exit 1' HUP INT TERM
        curl -q --proto '=https' --proto-redir '=https' -fsSL \
            --connect-timeout 5 --max-time 120 --output "$candidate" "$base_url/$asset"
        local actual
        actual=$(sha256sum <"$candidate")
        [[ ${actual%% *} == "$checksum" ]] || fail "release checksum did not match"
        grep -aFq -- "$marker" "$candidate" || fail "download is not a b9r executable"
        chmod 0755 -- "$candidate"
        "$candidate" --version >/dev/null || fail "downloaded b9r could not run"
        mv -fT -- "$candidate" "$target"
        printf 'b9r installed at %s\n' "$target"
    fi

    [[ $mode == --install ]] || exit 0
    if [[ ":$PATH:" != *":$bin_dir:"* ]]; then
        local rc= login_shell=${SHELL-}
        case "${login_shell##*/}" in
            bash) rc="$HOME/.bashrc" ;;
            zsh) rc="${ZDOTDIR:-$HOME}/.zshrc" ;;
        esac

        if [[ -n $rc ]]; then
            if [[ ! -f $rc ]] ||
                ! grep -Fxq -- '# baibysitter PATH' "$rc"; then
                if printf '\n%s\n' \
                    '# baibysitter PATH' \
                    'case ":$PATH:" in' \
                    '    *":$HOME/.local/bin:"*) ;;' \
                    '    *) export PATH="$HOME/.local/bin:$PATH" ;;' \
                    'esac' >>"$rc"; then
                    printf 'Added b9r to PATH in %s. Open a new terminal to use it.\n' "$rc"
                fi
            else
                printf 'Open a new terminal to load the PATH configured in %s.\n' "$rc"
            fi
        fi
        printf 'To use b9r in this shell now, run: export PATH="$HOME/.local/bin:$PATH"\n'
    fi
)

b9r_install "$@"
