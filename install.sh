#!/usr/bin/env bash

# Keep side effects behind the final call when this script is piped into Bash.
# Args: [--branch BRANCH] (default: main) or --help/-h.
# Creates a full checkout; host changes require an explicit b9r setup.
b9r_install() (
    set -euo pipefail

    # Args: message words. Prints them to stderr and exits the installer with 1.
    fail() { printf 'b9r: %s\n' "$*" >&2; exit 1; }

    local branch=main executable stage lock_fd
    while (( $# )); do
        case "$1" in
            --help|-h)
                printf 'Usage: install.sh [--branch BRANCH]\n'
                exit 0 ;;
            --branch)
                (( $# >= 2 )) || fail '--branch requires a branch name'
                branch=$2
                shift ;;
            *) fail 'usage: install.sh [--branch BRANCH]' ;;
        esac
        shift
    done
    [[ $OSTYPE == linux* ]] || fail 'b9r currently supports Linux and WSL'
    [[ $EUID -ne 0 ]] || fail 'run the installer as your regular user'
    : "${HOME:?HOME must point to your home directory}"
    command -v git >/dev/null || fail 'Git is required. Install Git and rerun the installer.'
    for executable in flock mktemp mv rm readlink; do
        command -v "$executable" >/dev/null || fail "Missing prerequisite: $executable"
    done
    branch=$(git check-ref-format --branch "$branch") || fail 'provide a valid branch name'
    [[ $HOME == /* && -d $HOME && -w $HOME ]] || fail 'HOME must be an absolute writable directory'
    umask 077

    # BEGIN GENERATED INSTALLER DEFAULTS (scripts/generate-installer-defaults.sh)
    # Do not edit this block; run the generator or --check in CI.
    local origin='https://github.com/praml-dev/baibysitter.git'
    # END GENERATED INSTALLER DEFAULTS
    local checkout="$HOME/.baibysitter" link="$HOME/.local/bin/b9r" parent
    for parent in "$HOME/.local" "$HOME/.local/bin"; do
        if [[ -e $parent || -L $parent ]]; then
            [[ -d $parent && -w $parent ]] || fail "$parent is not a writable directory"
        fi
    done
    if [[ -e $link || -L $link ]]; then
        [[ -L $link && $(readlink -- "$link") == "$checkout/b9r" ]] ||
            fail "$link already exists. Move it before installing this checkout."
    fi
    [[ ! -L $HOME/.b9r-install.lock ]] || fail 'the install lock must not be a symlink'
    exec {lock_fd}>>"$HOME/.b9r-install.lock"
    flock -w 10 "$lock_fd" || fail 'another installation is in progress'

    if [[ -e $checkout || -L $checkout ]]; then
        [[ ! -L $checkout && -d $checkout/.git && -x $checkout/b9r && -d $checkout/modules &&
            $(git -C "$checkout" config --local --get remote.origin.url) == "$origin" &&
            $(git -C "$checkout" rev-parse --is-shallow-repository) == false ]] ||
            fail "$checkout already exists and is not a full baibysitter checkout"
        [[ $(git -C "$checkout" symbolic-ref --quiet --short HEAD) == "$branch" ]] ||
            fail "$checkout is on another branch. Switch branches in that checkout."
        printf 'Checkout already exists; nothing was updated. Use b9r update for explicit updates.\n'
    else
        stage=$(mktemp -d -- "$HOME/.baibysitter-install.XXXXXXXX")
        trap 'rm -rf -- "$stage"' EXIT
        trap 'exit 1' HUP INT TERM
        GIT_TERMINAL_PROMPT=0 git clone --branch "$branch" -- "$origin" "$stage"
        [[ -x $stage/b9r && -d $stage/modules ]] ||
            fail "branch $branch does not contain the Bash CLI"
        mv -nT -- "$stage" "$checkout"
        [[ ! -e $stage ]] || fail 'the checkout path changed during cloning'
        printf 'Checkout created at %s\n' "$checkout"
    fi
    printf 'Host setup has not run. Run this command as your regular user:\n  %q setup\n' "$checkout/b9r"
)

b9r_install "$@"
