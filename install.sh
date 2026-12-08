#!/usr/bin/env bash

# Keep side effects behind the final call when this script is piped into Bash.
b9r_install() (
    set -euo pipefail

    fail() { printf 'b9r: %s\n' "$*" >&2; exit 1; }

    local branch=main installed=false
    case "$#:${1-}" in
        0:) ;;
        1:--help|1:-h)
            printf 'Usage: install.sh [--branch BRANCH]\n'
            exit 0 ;;
        2:--branch)
            branch=$2 ;;
        *) fail 'usage: install.sh [--branch BRANCH]' ;;
    esac
    [[ $OSTYPE == linux* ]] || fail 'b9r currently supports Linux and WSL'
    [[ $EUID -ne 0 ]] || fail 'run the installer as your regular user'
    : "${HOME:?HOME must point to your home directory}"
    umask 077

    if ! command -v git >/dev/null; then
        command -v apt-get >/dev/null && command -v sudo >/dev/null ||
            fail 'Git is required. Install it with your package manager and rerun the installer.'
        printf 'Git is missing. Install it with APT? [Y/n] ' >&2
        local answer
        if ! IFS= read -r answer 2>/dev/null </dev/tty || [[ -n $answer && $answer != [yY] && $answer != [yY][eE][sS] ]]; then
            fail 'Git installation skipped. Install Git and rerun the installer.'
        fi
        sudo apt-get update
        sudo -- env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l \
            apt-get --no-remove -o Dpkg::Options::=--force-confold install -y -- git
        command -v git >/dev/null || fail 'Git is still unavailable on PATH'
    fi
    branch=$(git check-ref-format --branch "$branch") || fail 'provide a valid branch name'


    local origin=https://github.com/praml-dev/baibysitter.git
    local checkout="$HOME/.baibysitter" bin_dir="$HOME/.local/bin"
    local link="$bin_dir/b9r" stage lock_fd
    mkdir -p -- "$bin_dir"
    exec {lock_fd}>>"$bin_dir/.b9r-install.lock"
    flock -w 10 "$lock_fd" || fail 'another installation is in progress'

    if [[ -e $link || -L $link ]]; then
        [[ -L $link && $(readlink -- "$link") == "$checkout/b9r" ]] ||
            fail "$link already exists. Move it before installing this checkout."
    fi

    if [[ -e $checkout || -L $checkout ]]; then
        [[ ! -L $checkout && -d $checkout/.git && -x $checkout/b9r &&
            $(git -C "$checkout" config --local --get remote.origin.url) == "$origin" ]] ||
            fail "$checkout already exists and is not a baibysitter checkout"
        [[ $(git -C "$checkout" symbolic-ref --quiet --short HEAD) == "$branch" ]] ||
            fail "$checkout is on another branch. Switch branches in that checkout."
        installed=true
    else
        stage=$(mktemp -d -- "$HOME/.baibysitter-install.XXXXXXXX")
        trap 'rm -rf -- "$stage"' EXIT
        trap 'exit 1' HUP INT TERM
        git clone --branch "$branch" -- "$origin" "$stage"
        [[ -x $stage/b9r && -d $stage/modules ]] ||
            fail "branch $branch does not contain the Bash CLI"
        mv -T -- "$stage" "$checkout"
    fi

    if [[ ! -L $link ]]; then
        ln -sT -- "$checkout/b9r" "$link"
    fi
    printf 'b9r installed at %s\n' "$link"

    if [[ ":$PATH:" != *":$bin_dir:"* ]]; then
        local rc= login_shell=${SHELL-}
        case "${login_shell##*/}" in
            bash) rc="$HOME/.bashrc" ;;
            zsh) rc="${ZDOTDIR:-$HOME}/.zshrc" ;;
        esac
        if [[ -n $rc ]] && ! grep -Fxqs -- '# baibysitter PATH' "$rc"; then
            if printf '\n%s\n' \
                '# baibysitter PATH' \
                'case ":$PATH:" in' \
                '    *":$HOME/.local/bin:"*) ;;' \
                '    *) export PATH="$HOME/.local/bin:$PATH" ;;' \
                'esac' >>"$rc"; then
                printf 'Added b9r to PATH in %s. Open a new terminal to use it.\n' "$rc"
            fi
        fi
        printf 'To use b9r now, run: export PATH="$HOME/.local/bin:$PATH"\n'
    fi
    if [[ $installed == true ]]; then
        "$checkout/b9r" update
    fi
    "$checkout/b9r" setup
)

b9r_install "$@"
