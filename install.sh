#!/usr/bin/env bash

# Keep side effects behind the final call when this script is piped into Bash.
# Args: [--branch BRANCH] (default: main) or --help/-h.
# Installs or updates the checkout under $HOME, then returns the setup status.
b9r_install() (
    set -euo pipefail

    # Args: message words. Prints them to stderr and exits the installer with 1.
    fail() { printf 'b9r: %s\n' "$*" >&2; exit 1; }

    local branch=main installed=false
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

    # $1: package name. Prints a version pin or returns nonzero if unavailable.
    apt_package_pin() {
        local version
        if ! version=$(apt_candidate "$1") || [[ ! $version =~ ^[0-9][a-zA-Z0-9:~.+-]*$ ]]; then
            printf 'b9r: No APT candidate for %s. Run sudo apt update and review the plan again.\n' "$1" >&2
            return 1
        fi
        printf '%s=%s\n' "$1" "$version"
    }

    # No arguments. Prints the local Docker ID, default runtime and registered runtimes.
    apt_docker_info() {
        [[ ! ${DOCKER_HOST+x} && ! ${DOCKER_CONTEXT+x} && $(docker context show) == default ]] || return 1
        docker info --format '{{if .ServerVersion}}{{.ID}} {{.DefaultRuntime}}{{range $name, $value := .Runtimes}} {{$name}}{{end}}{{end}}'
    }

    # No arguments. Checks for the current Podman user's existing subordinate UID/GID ranges.
    apt_require_subids() {
        local file uid
        if command -v getsubids >/dev/null; then
            [[ -n $(getsubids "$apt_user" 2>/dev/null) && -n $(getsubids -g "$apt_user" 2>/dev/null) ]]
            return
        fi
        uid=$(id -u) || return
        for file in /etc/subuid /etc/subgid; do
            awk -F: -v user="$apt_user" -v uid="$uid" \
                '($1 == user || $1 == uid) && $2 > 0 && $3 > 0 { found = 1 } END { exit !found }' "$file" || return
        done
    }

    # No arguments. Plans only the selected backend; repeats before each summary.
    apt_backend_plan() {
        local package= info id default runtimes containers wanted
        local simulation=("${apt_bootstrap_pins[@]}")
        apt_engine_pin= apt_uidmap_pin= apt_docker_state= apt_runtime_install=false
        apt_engine_action= apt_runtime_action= apt_access=
        case "$apt_engine" in
            docker)
                apt_access='Reuse current Docker access (no group changes)'
                if command -v docker >/dev/null; then
                    if ! info=$(apt_docker_info) ||
                        ! read -r id default runtimes <<<"$info" || [[ -z $id || -z $default ]]; then
                        printf 'b9r: cannot inspect local Docker. Check the default context and your Docker access.\n' >&2
                        return 1
                    fi
                    apt_docker_state="$id $default"
                    apt_engine_action='Reuse installed Docker without package changes'
                else
                    if command -v dockerd >/dev/null ||
                        [[ $(LC_ALL=C stat -Lc '%F' -- /var/run/docker.sock 2>/dev/null) == socket ||
                        ${DOCKER_HOST+x} || ${DOCKER_CONTEXT+x} ]]; then
                        printf 'b9r: found an existing Docker daemon without an available local client.\n' >&2
                        return 1
                    fi
                    package=docker.io
                    apt_engine_action='Install Docker'
                    apt_access="Add $apt_user to the local docker group if needed (root-level host access)"
                    command -v sg >/dev/null || { printf 'b9r: missing prerequisite: sg\n' >&2; return 1; }
                fi
                case "$apt_runtime" in
                    builtin) apt_runtime_action='Use the Docker daemon default; do not change it' ;;
                    sysbox|gvisor)
                        if [[ $apt_runtime == sysbox ]]; then wanted=sysbox-runc; else wanted=runsc; fi
                        if [[ " ${runtimes-} " == *" $wanted "* ]]; then
                            apt_runtime_action="Use the registered $wanted runtime for new workspaces only"
                        elif [[ $apt_runtime == gvisor ]] || command -v sysbox-runc >/dev/null; then
                            printf 'b9r: %s is not registered. Configure it on the Docker host and retry.\n' "$wanted" >&2
                            return 1
                        else
                            if [[ -n $apt_docker_state ]]; then
                                containers=$(docker ps --all --quiet) || return
                                if [[ -n $containers ]]; then
                                    printf 'b9r: Sysbox package installation is deferred on a Docker host with containers. No containers will be removed.\n' >&2
                                    return 1
                                fi
                            fi
                            case "$apt_arch" in amd64|arm64) ;; *)
                                printf 'b9r: Sysbox is unavailable for %s\n' "$apt_arch" >&2
                                return 1 ;;
                            esac
                            if ! command -v curl >/dev/null || ! command -v sha256sum >/dev/null; then
                                printf 'b9r: Sysbox installation requires curl and sha256sum.\n' >&2
                                return 1
                            fi
                            apt_runtime_install=true
                            apt_runtime_action="Install Sysbox $apt_sysbox_release ($apt_arch, checksum verified); may restart Docker"
                        fi ;;
                esac ;;
            podman)
                apt_access='Use local rootless Podman (no Docker group)'
                apt_runtime_action='Use the built-in OCI runtime'
                if [[ ${CONTAINER_HOST+x} || ${CONTAINER_CONNECTION+x} ]]; then
                    printf 'b9r: this install plan requires local rootless Podman without a connection override.\n' >&2
                    return 1
                fi
                if ! apt_require_subids; then
                    printf 'b9r: local rootless Podman needs subordinate UID and GID ranges for %s.\n' "$apt_user" >&2
                    return 1
                fi
                if command -v podman >/dev/null; then
                    # Podman may initialize local state even for info; check after approval.
                    apt_engine_action='Reuse installed Podman after verifying it is local and rootless'
                else
                    package=podman
                    apt_engine_action='Install Podman (experimental)'
                fi
                if ! command -v newuidmap >/dev/null || ! command -v newgidmap >/dev/null; then
                    apt_uidmap_pin=$(apt_package_pin uidmap) || return
                fi ;;
        esac
        if [[ -n $package ]]; then
            apt_engine_pin=$(apt_package_pin "$package") || return
            simulation+=("$apt_engine_pin")
        fi
        if [[ -n $apt_uidmap_pin ]]; then simulation+=("$apt_uidmap_pin"); fi
        if (( ${#simulation[@]} )); then
            apt-get --simulate --no-remove install -- "${simulation[@]}" >/dev/null ||
                { printf 'b9r: APT cannot install the planned packages without removals\n' >&2; return 1; }
        fi
    }

    # $1: menu label; $2 onward: options. Prints the choice, or nothing to go back.
    apt_choose() {
        local label=$1 answer option index
        shift
        while :; do
            printf '%s [' "$label" >&"$prompt_fd"
            index=0
            for option; do
                printf '%s=%s, ' "$((++index))" "$option" >&"$prompt_fd"
            done
            printf 'Enter=back]: ' >&"$prompt_fd"
            IFS= read -r -u "$prompt_fd" answer || return 1
            if [[ -z $answer || ${answer,,} == n ]]; then return 0; fi
            index=0
            for option; do
                if [[ ${answer,,} == "$option" || $answer == "$((++index))" ]]; then
                    printf '%s\n' "$option"
                    return
                fi
            done
            printf 'Enter an option number or press Enter to go back.\n' >&"$prompt_fd"
        done
    }

    # No arguments. Checks common prerequisites, then displays and edits read-only plans.
    # Returns only after the terminal explicitly approves a valid plan.
    apt_plan() {
        local executable package answer path_change ready selection packages services
        for executable in apt-get apt-cache dpkg sudo flock readlink stat; do
            command -v "$executable" >/dev/null || fail "Missing prerequisite: $executable"
        done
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

        apt_arch=$(dpkg --print-architecture)
        apt_user=$(id -un)
        for package in "${missing[@]}"; do
            apt_bootstrap_pins+=("$(apt_package_pin "$package")") || exit 1
        done
        if ! { exec {prompt_fd}<>/dev/tty; } 2>/dev/null; then
            fail 'a controlling terminal is required to approve this plan; nothing was installed'
        fi
        while :; do
            printf '\nBaibysitter | Debian / Ubuntu install plan\n\n' >&"$prompt_fd"
            ready=false
            if apt_backend_plan >&"$prompt_fd" 2>&"$prompt_fd"; then ready=true; fi
            {
                printf '  %-13s %s\n' '1 Engine' "$apt_engine" '2 Runtime' "$apt_runtime"
                if [[ $ready == true ]]; then
                    packages=("${apt_bootstrap_pins[@]}")
                    [[ -z $apt_engine_pin ]] || packages+=("$apt_engine_pin")
                    [[ -z $apt_uidmap_pin ]] || packages+=("$apt_uidmap_pin")
                    services='No engine or runtime maintenance planned'
                    if [[ -n $apt_engine_pin || $apt_runtime_install == true ]]; then
                        services='Approved packages may start or restart services; no existing containers will be removed'
                    fi
                    printf '  %-13s %s\n' Engine "$apt_engine_action" Runtime "$apt_runtime_action"
                    if (( ${#packages[@]} )); then
                        printf '  APT packages:\n'
                        printf '    %s\n' "${packages[@]}"
                        printf '    plus dependencies\n'
                    else
                        printf '  APT packages: none\n'
                    fi
                    printf '  %-13s %s\n' Services "$services" Access "$apt_access"
                else
                    printf '  This selection cannot be applied. Change the engine/runtime or abort.\n'
                fi
                printf '  %-13s %s\n' \
                    Checkout "$checkout (branch $branch)" \
                    Command "$link" \
                    PATH "$path_change" \
                    Verification 'Start and remove a test workspace, start the LLM proxy, then save defaults'
                if [[ $ready == true ]]; then printf '\n  y  Apply this plan (sudo may ask for your password)\n'; fi
                printf '  n  Abort (also Enter). No changes have been applied.\n'
                printf 'Choice [1/2/y/N]: '
            } >&"$prompt_fd"
            IFS= read -r -u "$prompt_fd" answer || fail 'installation declined; nothing was installed'
            case "${answer,,}" in
                1)
                    selection=$(apt_choose 'Change engine' docker podman) || fail 'installation declined; nothing was installed'
                    if [[ -n $selection && $selection != "$apt_engine" ]]; then
                        apt_engine=$selection
                        if [[ $apt_engine == docker ]]; then apt_runtime=sysbox; else apt_runtime=builtin; fi
                    fi ;;
                2)
                    if [[ $apt_engine == docker ]]; then
                        selection=$(apt_choose 'Change runtime' sysbox builtin gvisor) || fail 'installation declined; nothing was installed'
                        if [[ -n $selection ]]; then apt_runtime=$selection; fi
                    else
                        printf 'Podman supports only builtin.\n' >&"$prompt_fd"
                    fi ;;
                y|yes)
                    if [[ $ready == true ]]; then
                        exec {prompt_fd}>&-
                        return 0
                    fi ;;
                ''|n|no) fail 'installation declined; nothing was installed' ;;
                *) printf 'Choose 1, 2, y, or n.\n' >&"$prompt_fd" ;;
            esac
        done
    }

    local package answer
    local apt_plan_enabled=false apt_arch apt_user prompt_fd apt_sysbox_release=0.7.2
    local apt_engine=${B9R_ENGINE-docker} apt_runtime=${B9R_RUNTIME-sysbox}
    if [[ $apt_engine == podman && ! ${B9R_RUNTIME+x} ]]; then apt_runtime=builtin; fi
    local apt_engine_pin apt_uidmap_pin apt_docker_state apt_runtime_install apt_engine_action apt_runtime_action apt_access
    local missing=() apt_bootstrap_pins=()
    for package in git jq; do
        if ! command -v "$package" >/dev/null; then
            missing+=("$package")
        fi
    done
    if [[ ! -e $checkout && ! -L $checkout ]] &&
        grep -Eq '^ID=(debian|ubuntu)$' /etc/os-release; then
        case "$apt_engine/$apt_runtime" in
            docker/sysbox|docker/builtin|docker/gvisor|podman/builtin) ;;
            *) fail "unsupported engine and runtime: $apt_engine + $apt_runtime" ;;
        esac
        apt_plan_enabled=true
        apt_plan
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
    if [[ $apt_plan_enabled == false ]]; then
        branch=$(git check-ref-format --branch "$branch") || fail 'provide a valid branch name'
    fi
    mkdir -p -- "$bin_dir"
    exec {lock_fd}>>"$bin_dir/.b9r-install.lock"
    flock -w 10 "$lock_fd" || fail 'another installation is in progress'

    if [[ $apt_plan_enabled == true ]]; then
        [[ ! -e $checkout && ! -L $checkout && ! -e $link && ! -L $link ]] ||
            fail 'the install paths changed after approval; rerun the installer to review a new plan'
        if (( ${#apt_bootstrap_pins[@]} )); then
            sudo -- env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l \
                apt-get --no-remove -o Dpkg::Options::=--force-confold install -y -- "${apt_bootstrap_pins[@]}"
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
        [[ $apt_plan_enabled == false ]] || fail 'the checkout path changed after approval'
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
        if [[ $apt_plan_enabled == true ]]; then
            GIT_TERMINAL_PROMPT=0 git clone --branch "$branch" -- "$origin" "$stage"
        else
            git clone --branch "$branch" -- "$origin" "$stage"
        fi
        [[ -x $stage/b9r && -d $stage/modules ]] ||
            fail "branch $branch does not contain the Bash CLI"
        if [[ $apt_plan_enabled == true && ! -f $stage/lib/install-apt.sh ]]; then
            fail "branch $branch does not support one-confirmation Debian/Ubuntu installation"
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
            elif [[ $apt_plan_enabled == true ]]; then
                fail "could not update $rc. The checkout and link were kept; review the error before continuing setup."
            fi
        fi
        printf 'To use b9r now, run: export PATH="$HOME/.local/bin:$PATH"\n'
    fi
    if [[ $installed == true ]]; then
        "$checkout/b9r" update
    fi
    if [[ $apt_plan_enabled == true ]]; then
        bash "$checkout/lib/install-apt.sh" "$apt_arch" "$apt_sysbox_release" "$apt_user" \
            "$apt_engine" "$apt_runtime" "$apt_engine_pin" "$apt_uidmap_pin" "$apt_docker_state" "$apt_runtime_install" ||
            fail "setup did not finish. Approved changes already made were kept. Review the error and run $link setup to recover."
        printf 'Setup complete. Start a new login session to use b9r.\n'
    else
        "$checkout/b9r" setup
    fi
)

b9r_install "$@"
