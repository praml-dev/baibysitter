#!/usr/bin/env bash

# The final call keeps a truncated curl stream from starting the installation.
b9r_install() (
    set -euo pipefail

    fail() { printf 'b9r: %s\n' "$*" >&2; exit 1; }

    local mode=${1:---install}
    case "$mode" in
        --install|--update|--prompt) ;;
        *) fail "usage: install.sh [--install|--update|--prompt]" ;;
    esac
    [[ $# -le 1 ]] || fail "expected at most one argument"
    [[ $OSTYPE == linux* ]] || fail "b9r currently supports Linux and WSL"
    [[ $EUID -ne 0 ]] || fail "run the installer as your regular user"
    : "${HOME:?HOME must point to your home directory}"
    umask 077

    local bin_dir="$HOME/.local/bin" target candidate lock_fd
    local source_url=https://raw.githubusercontent.com/praml-dev/baibysitter/main/b9r
    local marker='# baibysitter-managed-cli'
    target="$bin_dir/b9r"

    mkdir -p -- "$bin_dir"
    exec {lock_fd}>>"$bin_dir/.b9r-install.lock"
    flock -w 10 "$lock_fd" || fail "another installation is in progress"

    if [[ -e $target || -L $target ]]; then
        [[ ! -L $target && -f $target && -O $target ]] &&
            grep -Fxq -- "$marker" "$target" ||
            fail "$target exists and is not a user-owned b9r installation"
    elif [[ $mode != --install ]]; then
        fail "no b9r installation at $target"
    fi

    candidate=$(mktemp -- "$bin_dir/.b9r.XXXXXXXX")
    trap 'rm -f -- "$candidate"' EXIT
    trap 'exit 1' HUP INT TERM
    curl -q --proto '=https' --proto-redir '=https' -fsSL \
        --connect-timeout 5 --max-time 20 --output "$candidate" "$source_url"
    [[ $(head -n 1 -- "$candidate") == '#!/usr/bin/env bash' ]] &&
        grep -Fxq -- "$marker" "$candidate" &&
        [[ $(tail -n 1 -- "$candidate") == '# end of baibysitter CLI' ]] ||
        fail "download is not a b9r executable"
    bash -n "$candidate" || fail "download failed the Bash syntax check"

    if [[ -x $target ]] && cmp -s -- "$target" "$candidate"; then
        if [[ $mode != --prompt ]]; then
            printf 'b9r is already up to date.\n'
        fi
    else
        if [[ $mode == --prompt ]]; then
            local answer
            printf 'A b9r update is available. Install it now? [y/N] ' >&2
            read -r answer || exit 0
            [[ $answer == [yY] || $answer == [yY][eE][sS] ]] || exit 0
        fi
        chmod 0755 -- "$candidate"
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
