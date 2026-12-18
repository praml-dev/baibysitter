#!/usr/bin/env bash

# Keep side effects behind the final call when this script is piped into Bash.
# Args: [--branch BRANCH] (default: main), or --help/-h to print usage.
# Installs or updates the checkout under $HOME, then returns the setup status.
b9r_install() (
    set -euo pipefail

    # Args: message words. Prints them to stderr and exits the installer with 1.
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

    local origin=https://github.com/praml-dev/baibysitter.git
    local checkout="$HOME/.baibysitter" bin_dir="$HOME/.local/bin"
    local link="$bin_dir/b9r" stage lock_fd
    local rc= login_shell=${SHELL-}
    case "${login_shell##*/}" in
        bash) rc="$HOME/.bashrc" ;;
        zsh) rc="${ZDOTDIR:-$HOME}/.zshrc" ;;
    esac

    # $1: APT package name. Prints the candidate version from the existing lists.
    apt_candidate() {
        LC_ALL=C apt-cache policy "$1" | awk '$1 == "Candidate:" && $2 != "(none)" { print $2 }'
    }

    # $1: package name. Prints a version pin or aborts if the lists cannot supply one.
    wsl_package_pin() {
        local version
        version=$(apt_candidate "$1") && [[ $version =~ ^[0-9][a-zA-Z0-9:~.+-]*$ ]] ||
            fail "No APT candidate for $1. Run sudo apt update and rerun the installer."
        printf '%s=%s\n' "$1" "$version"
    }

    # No arguments. Rejects host states outside the approved fresh Docker setup.
    wsl_require_clean_docker() {
        local executable
        for executable in docker dockerd sysbox-runc; do
            if command -v "$executable" >/dev/null; then
                fail "Found $executable. The fresh WSL installer will not change an existing backend."
            fi
        done
        [[ $(LC_ALL=C stat -Lc '%F' -- /var/run/docker.sock 2>/dev/null) != socket &&
            ! ${DOCKER_HOST+x} && ! ${DOCKER_CONTEXT+x} ]] ||
            fail 'the fresh WSL installer requires a new local Docker backend'
    }

    # No arguments. Runs read-only checks and sets the package, architecture and user plan.
    # Returns only after the terminal explicitly approves that plan.
    wsl_plan() {
        local executable package answer path_change
        for executable in apt-get apt-cache dpkg curl sudo flock sg stat readlink sha256sum; do
            command -v "$executable" >/dev/null || fail "Missing prerequisite: $executable"
        done
        wsl_require_clean_docker
        [[ $branch =~ ^[a-zA-Z0-9][a-zA-Z0-9._/-]*$ && $branch != *..* &&
            $branch != *//* && $branch != */ && $branch != *. &&
            "/$branch/" != */.* && "/$branch/" != *.lock/* ]] ||
            fail 'provide a valid branch name'
        [[ ! -e $link && ! -L $link ]] ||
            fail "$link already exists. Move it before installing this checkout."
        [[ -d $HOME && -w $HOME ]] || fail 'HOME must be a writable directory'
        local parent
        for parent in "$HOME/.local" "$bin_dir"; do
            if [[ -e $parent || -L $parent ]]; then
                [[ -d $parent && -w $parent ]] || fail "$parent is not a writable directory"
            fi
        done
        path_change='already on PATH'
        if [[ ":$PATH:" != *":$bin_dir:"* ]]; then
            path_change='add ~/.local/bin to your shell PATH manually'
            if [[ -n $rc ]]; then
                if [[ -e $rc || -L $rc ]]; then
                    [[ -f $rc && -w $rc ]] || fail "$rc is not a writable shell startup file"
                fi
                path_change="$rc (add PATH entry if absent)"
            fi
        fi

        wsl_arch=$(dpkg --print-architecture)
        case "$wsl_arch" in amd64|arm64) ;; *) fail "Sysbox is unavailable for $wsl_arch" ;; esac
        wsl_user=$(id -un)
        wsl_docker_pin=$(wsl_package_pin docker.io) || exit 1
        for package in "${missing[@]}"; do
            wsl_bootstrap_pins+=("$(wsl_package_pin "$package")") || exit 1
        done
        apt-get --simulate --no-remove install -- "${wsl_bootstrap_pins[@]}" "$wsl_docker_pin" >/dev/null ||
            fail 'APT cannot install the planned Debian packages without removals'

        if ! { exec {prompt_fd}<>/dev/tty; } 2>/dev/null; then
            fail 'a controlling terminal is required to approve this plan; nothing was installed'
        fi
        {
            printf '\nBaibysitter | Debian WSL2 install plan\n\n'
            printf '  %-13s %s\n' \
                Backend "Docker + Sysbox $wsl_sysbox_release ($wsl_arch; verified release package)" \
                'APT packages' "${wsl_bootstrap_pins[*]}${wsl_bootstrap_pins[*]:+ }$wsl_docker_pin (plus dependencies)" \
                Checkout "$checkout (branch $branch)" \
                Command "$link" \
                PATH "$path_change" \
                Access "Add $wsl_user to the local docker group if needed (root-level host access)" \
                Services 'Package scripts may start or restart Docker and Sysbox' \
                Verification 'Start and remove a test workspace, start the LLM proxy, then save defaults'
            printf '\nNo changes have been applied. Sudo may ask for your password after approval.\n'
            printf 'Apply this plan? [y/N] '
        } >&"$prompt_fd"
        IFS= read -r -u "$prompt_fd" answer || fail 'installation declined; nothing was installed'
        exec {prompt_fd}>&-
        [[ ${answer,,} == y || ${answer,,} == yes ]] || fail 'installation declined; nothing was installed'
    }

    local package answer kernel
    local wsl=false wsl_arch wsl_user wsl_docker_pin prompt_fd wsl_sysbox_release=0.7.2
    local missing=() wsl_bootstrap_pins=()
    for package in git jq; do
        if ! command -v "$package" >/dev/null; then
            missing+=("$package")
        fi
    done
    if [[ ! -e $checkout && ! -L $checkout && ${B9R_ENGINE-docker} == docker &&
        ${B9R_RUNTIME-sysbox} == sysbox ]] && grep -qx 'ID=debian' /etc/os-release &&
        kernel=$(uname -r) && [[ ${kernel,,} == *microsoft*wsl2* ]]; then
        wsl=true
        wsl_plan
    elif (( ${#missing[@]} )); then
        command -v apt-get >/dev/null && command -v sudo >/dev/null ||
            fail "Missing packages: ${missing[*]}. Install them and rerun the installer."
        printf 'Missing packages: %s. Install with APT? [Y/n] ' "${missing[*]}" >&2
        if ! IFS= read -r answer 2>/dev/null </dev/tty || [[ -n $answer && $answer != [yY] && $answer != [yY][eE][sS] ]]; then
            fail "Package installation skipped. Install ${missing[*]} and rerun the installer."
        fi
        sudo apt-get update
        sudo -- env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l \
            apt-get --no-remove -o Dpkg::Options::=--force-confold install -y -- "${missing[@]}"
        for package in "${missing[@]}"; do
            command -v "$package" >/dev/null || fail "$package is still unavailable on PATH"
        done
    fi
    if [[ $wsl == false ]]; then
        branch=$(git check-ref-format --branch "$branch") || fail 'provide a valid branch name'
    fi
    mkdir -p -- "$bin_dir"
    exec {lock_fd}>>"$bin_dir/.b9r-install.lock"
    flock -w 10 "$lock_fd" || fail 'another installation is in progress'

    if [[ $wsl == true ]]; then
        [[ ! -e $checkout && ! -L $checkout && ! -e $link && ! -L $link ]] ||
            fail 'the install paths changed after approval; rerun the installer to review a new plan'
        wsl_require_clean_docker
        if (( ${#wsl_bootstrap_pins[@]} )); then
            sudo -- env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l \
                apt-get --no-remove -o Dpkg::Options::=--force-confold install -y -- "${wsl_bootstrap_pins[@]}"
        fi
        for package in git jq; do
            command -v "$package" >/dev/null || fail "$package is still unavailable on PATH"
        done
        branch=$(git check-ref-format --branch "$branch") || fail 'provide a valid branch name'
    fi

    if [[ -e $link || -L $link ]]; then
        [[ -L $link && $(readlink -- "$link") == "$checkout/b9r" ]] ||
            fail "$link already exists. Move it before installing this checkout."
    fi

    if [[ -e $checkout || -L $checkout ]]; then
        [[ $wsl == false ]] || fail 'the checkout path changed after approval'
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
        if [[ $wsl == true ]]; then
            GIT_TERMINAL_PROMPT=0 git clone --branch "$branch" -- "$origin" "$stage"
        else
            git clone --branch "$branch" -- "$origin" "$stage"
        fi
        [[ -x $stage/b9r && -d $stage/modules ]] ||
            fail "branch $branch does not contain the Bash CLI"
        if [[ $wsl == true && ! -f $stage/lib/install-debian-wsl.sh ]]; then
            fail "branch $branch does not support one-confirmation Debian WSL2 installation"
        fi
        mv -nT -- "$stage" "$checkout"
        [[ ! -e $stage ]] || fail 'the checkout path changed during cloning'
    fi

    if [[ ! -L $link ]]; then
        ln -sT -- "$checkout/b9r" "$link"
    fi
    printf 'b9r installed at %s\n' "$link"

    if [[ ":$PATH:" != *":$bin_dir:"* ]]; then
        if [[ -n $rc ]] && ! grep -Fxqs -- '# baibysitter PATH' "$rc"; then
            if printf '\n%s\n' \
                '# baibysitter PATH' \
                'case ":$PATH:" in' \
                '    *":$HOME/.local/bin:"*) ;;' \
                '    *) export PATH="$HOME/.local/bin:$PATH" ;;' \
                'esac' >>"$rc"; then
                printf 'Added b9r to PATH in %s. Open a new terminal to use it.\n' "$rc"
            elif [[ $wsl == true ]]; then
                fail "could not update $rc. The checkout and link were kept; review the error before continuing setup."
            fi
        fi
        printf 'To use b9r now, run: export PATH="$HOME/.local/bin:$PATH"\n'
    fi
    if [[ $installed == true ]]; then
        "$checkout/b9r" update
    fi
    if [[ $wsl == true ]]; then
        bash "$checkout/lib/install-debian-wsl.sh" "$wsl_arch" "$wsl_sysbox_release" "$wsl_user" "$wsl_docker_pin" ||
            fail "setup did not finish. Approved changes already made were kept. Review the error and run $link setup to recover."
        printf 'Setup complete. Start a new Debian WSL session to use b9r.\n'
    else
        "$checkout/b9r" setup
    fi
)

b9r_install "$@"
