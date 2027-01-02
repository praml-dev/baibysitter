#!/usr/bin/env bash

source "$(dirname -- "${BASH_SOURCE[0]}")/defaults.sh"
source "$(dirname -- "${BASH_SOURCE[0]}")/setup-docker.sh"
setup_sysbox_release=$B9R_DEFAULT_SYSBOX_RELEASE

# Args: message words. Prints them to stderr and returns 1.
setup_error() { printf 'b9r setup: %s\n' "$*" >&2; return 1; }

# No arguments. Validates command/PATH changes for the installed checkout only.
# Development checkouts never take over the installed command.
setup_command_plan() {
    setup_link_description='unchanged (development checkout)'
    setup_path_change='unchanged (development checkout)'
    setup_bin_dir="$HOME/.local/bin"
    setup_link="$setup_bin_dir/b9r"
    setup_rc=
    setup_bash_rc="$HOME/.bashrc"
    setup_zsh_rc="${ZDOTDIR:-$HOME}/.zshrc"
    setup_bash_hook=false
    setup_zsh_hook=false
    [[ $B9R_ROOT -ef $HOME/.baibysitter && ! -L $HOME/.baibysitter ]] || return 0
    (( EUID != 0 )) || { setup_error 'run installed setup as your regular user'; return 1; }
    local parent login_shell=${SHELL-}
    for parent in "$HOME/.local" "$setup_bin_dir"; do
        if [[ -e $parent || -L $parent ]]; then
            [[ -d $parent && -w $parent ]] || { setup_error "$parent is not a writable directory"; return 1; }
        fi
    done
    if [[ -e $setup_link || -L $setup_link ]]; then
        [[ -L $setup_link && $setup_link -ef $B9R_ROOT/b9r ]] ||
            { setup_error "$setup_link already exists. Move it before setting up this checkout."; return 1; }
    fi
    setup_link_description=$setup_link
    setup_path_change='already on PATH'
    case "${login_shell##*/}" in
        bash) setup_rc=$setup_bash_rc ;;
        zsh) setup_rc=$setup_zsh_rc ;;
    esac
    if [[ ":$PATH:" != *":$setup_bin_dir:"* ]]; then
        if [[ -n $setup_rc ]]; then
            setup_path_change="$setup_rc (add PATH entry if absent)"
            if [[ ( -e $setup_rc || -L $setup_rc ) && ( ! -f $setup_rc || ! -w $setup_rc ) ]]; then
                setup_error "$setup_rc is not a writable shell startup file"
                return
            fi
        else
            setup_path_change='add ~/.local/bin to your shell PATH manually'
        fi
    fi
    # Users can enter Bash from a non-Bash login shell.
    if ! grep -Fxqs -- '# baibysitter active workspace' "$setup_bash_rc"; then
        setup_bash_hook=true
        setup_path_change+="; $setup_bash_rc (load Bash workspace integration)"
        if [[ ( -e $setup_bash_rc || -L $setup_bash_rc ) && ( ! -f $setup_bash_rc || ! -w $setup_bash_rc ) ]]; then
            setup_error "$setup_bash_rc is not a writable shell startup file"
            return
        fi
    fi
    if [[ ${login_shell##*/} == zsh ]] || command -v zsh >/dev/null; then
        if ! grep -Fxqs -- '# baibysitter zsh integration' "$setup_zsh_rc"; then
            setup_zsh_hook=true
            setup_path_change+="; $setup_zsh_rc (load Zsh workspace integration)"
            if [[ ! -d ${setup_zsh_rc%/*} || ! -w ${setup_zsh_rc%/*} ||
                ( ( -e $setup_zsh_rc || -L $setup_zsh_rc ) && ( ! -f $setup_zsh_rc || ! -w $setup_zsh_rc ) ) ]]; then
                setup_error "$setup_zsh_rc is not a writable shell startup file"
                return
            fi
        fi
    fi
}

# No arguments. Creates the installed command and shell PATH entry after setup.
setup_install_command() {
    [[ $B9R_ROOT -ef $HOME/.baibysitter && ! -L $HOME/.baibysitter ]] || return 0
    # Revalidate paths in case they changed during provisioning.
    setup_command_plan || return
    mkdir -p -- "$setup_bin_dir" || return
    if [[ ! -L $setup_link ]]; then ln -sT -- "$HOME/.baibysitter/b9r" "$setup_link" || return; fi
    if [[ ":$PATH:" != *":$setup_bin_dir:"* ]]; then
        if [[ -n $setup_rc ]] && ! grep -Fxqs -- '# baibysitter PATH' "$setup_rc"; then
            printf '\n%s\n' \
                '# baibysitter PATH' \
                'case ":$PATH:" in' \
                '    *":$HOME/.local/bin:"*) ;;' \
                '    *) export PATH="$HOME/.local/bin:$PATH" ;;' \
                'esac' >>"$setup_rc" || return
            printf 'Added b9r to PATH in %s.\n' "$setup_rc"
        fi
        printf 'To use b9r now, run: export PATH="$HOME/.local/bin:$PATH"\n'
    fi
    if [[ $setup_bash_hook == true ]] && ! grep -Fxqs -- '# baibysitter active workspace' "$setup_bash_rc"; then
        printf '\n%s\n' \
            '# baibysitter active workspace' \
            'if [[ -r "$HOME/.baibysitter/lib/b9r.bash" ]]; then' \
            '    source "$HOME/.baibysitter/lib/b9r.bash"' \
            'fi' >>"$setup_bash_rc" || return
    fi
    if [[ $setup_zsh_hook == true ]] && ! grep -Fxqs -- '# baibysitter zsh integration' "$setup_zsh_rc"; then
        printf '\n%s\n' \
            '# baibysitter zsh integration' \
            'if [[ -r "$HOME/.baibysitter/lib/b9r.zsh" ]]; then' \
            '    source "$HOME/.baibysitter/lib/b9r.zsh"' \
            'fi' >>"$setup_zsh_rc" || return
    fi
}

# $1: prompt; optional $2: Enter's default (Y or N, default N). Uses $prompt_fd.
# Returns 0 for yes, 1 for any other answer or a read failure.
setup_confirm() {
    local answer default=${2-N} choices=y/N
    if [[ $default == Y ]]; then choices=Y/n; fi
    printf '%s [%s] ' "$1" "$choices" >&"$prompt_fd"
    IFS= read -r -u "$prompt_fd" answer || return 1
    answer=${answer:-$default}
    [[ $answer == [yY] || $answer == [yY][eE][sS] ]]
}

# Args: command and its arguments. Runs directly as root or through sudo;
# forwards output and status.
setup_as_root() {
    if (( EUID == 0 )); then "$@"; else sudo -- "$@"; fi
}

# Args: command and its arguments. When $setup_docker_group is true, runs
# through sg docker with stdin from /dev/null; forwards the status.
setup_with_docker_group() {
    if [[ $setup_docker_group == false ]]; then
        "$@"
        return
    fi

    # sg passes its command to /bin/sh. Quote each argument for that shell.
    local argument invocation=exec
    for argument; do
        invocation+=" '${argument//\'/\'\\\'\'}'"
    done
    sg docker -c "$invocation" </dev/null
}

# Optional $1: account already approved for Docker group enrollment.
# Returns 0 if Docker is accessible, directly or via sg; otherwise reports an error.
# Without prior approval, may prompt before changing group membership.
setup_docker_access() {
    local approved_user=${1-} error socket=/var/run/docker.sock type owner group gid permissions user groups
    if error=$(docker info 2>&1 >/dev/null); then return 0; fi

    if (( EUID == 0 )) ||
        [[ $(docker context show 2>/dev/null) != default ]] ||
        [[ -n ${DOCKER_HOST-} && $DOCKER_HOST != unix:///var/run/docker.sock && $DOCKER_HOST != unix:///run/docker.sock ]] ||
        ! read -r type owner group gid permissions < <(LC_ALL=C stat -Lc '%F %u %G %g %A' -- "$socket" 2>/dev/null) ||
        [[ $type != socket || $owner != 0 || $group != docker || ! $gid =~ ^[0-9]+$ || ${permissions:5:1} != w ]]; then
        printf '%s\n' "$error" >&2
        setup_error 'could not access the selected Docker daemon. Check that Docker is running and this user can use its socket'
        return
    fi
    if [[ " $(id -G) " == *" $gid "* ]]; then
        printf '%s\n' "$error" >&2
        setup_error "this session already has the docker group. Check access to $socket"
        return
    fi

    user=$(id -un) || return
    groups=$(id -G "$user") || return
    if [[ " $groups " != *" $gid "* ]]; then
        if [[ -n $approved_user ]]; then
            if [[ $user != "$approved_user" ]]; then
                setup_error 'the Docker account changed after approval'
                return
            fi
        elif ! setup_confirm "Add $user to the local docker group? This grants root-level access to Docker."; then
            setup_error "Docker access was declined for $user"
            return
        fi
        setup_as_root usermod -aG docker -- "$user" || return
    fi

    setup_docker_group=true
    if ! setup_with_docker_group docker info >/dev/null; then
        setup_error 'sign out and back in or run newgrp docker, then rerun b9r setup'
        return
    fi
    printf 'Setup can now access Docker. Run newgrp docker or sign in again to activate the group in your shell.\n'
}

# $1: package name. Prints the installed version or returns 1 if not installed.
setup_package_version() {
    local status version
    read -r status version < <(dpkg-query -W -f='${db:Status-Status} ${Version}\n' "$1" 2>/dev/null) ||
        return 1
    [[ $status == installed ]] && printf '%s\n' "$version"
}

# $1: component (docker, gvisor, or sysbox). Prints the managed
# package name, preferring installed packages or official Docker for fresh hosts.
setup_package() {
    case "$1" in
        docker)
            if setup_package_version docker.io >/dev/null && ! setup_package_version docker-ce >/dev/null; then
                printf '%s\n' docker.io
            else
                printf '%s\n' docker-ce
            fi ;;
        gvisor) printf '%s\n' runsc ;;
        sysbox) printf '%s\n' sysbox-ce ;;
    esac
}

# $1: Docker engine package. Keep Buildx in the same package family.
setup_buildx_package() {
    case "$1" in
        docker.io) printf '%s\n' docker-buildx ;;
        docker-ce) printf '%s\n' docker-buildx-plugin ;;
        *) return 1 ;;
    esac
}

# No daemon access is needed to check the selected CLI plugin.
setup_buildx_available() { docker buildx version >/dev/null 2>&1; }

# $1: installed Docker engine package; APT metadata has already been refreshed.
setup_maintain_buildx() {
    local package candidate
    if setup_buildx_available; then return 0; fi
    package=$(setup_buildx_package "$1") || return
    candidate=$(setup_candidate "$package") || return
    if [[ ! $candidate =~ ^[0-9][a-zA-Z0-9:~.+-]*$ ]]; then
        setup_error "no APT candidate for $package; install Docker Buildx through the Docker package source"
        return
    fi
    if ! setup_confirm "Install $package $candidate for Docker BuildKit? Package scripts may restart services." Y; then
        printf 'Skipped maintenance for Docker Buildx.\n'
        return 0
    fi
    setup_apt_install "$package=$candidate" || return
    setup_buildx_available || setup_error 'Docker Buildx is still unavailable; check the Docker CLI plugin configuration'
}

# Print the Compose package matching the managed Docker package source.
setup_compose_package() {
    local engine_package
    engine_package=$(setup_package docker) || return
    setup_package_version "$engine_package" >/dev/null || return 1
    case "$engine_package" in
        docker-ce) printf '%s\n' docker-compose-plugin ;;
        docker.io)
            if grep -Eq '^ID=ubuntu$' /etc/os-release; then
                printf '%s\n' docker-compose-v2
            elif grep -Eq '^ID=debian$' /etc/os-release; then
                printf '%s\n' docker-compose
            else
                return 1
            fi ;;
        *) return 1 ;;
    esac
}

# Optional 'interactive' adds status markers without changing --status output.
setup_compose_status() (
    source "$(dirname -- "${BASH_SOURCE[0]}")/engines/docker.sh"
    local version package candidate=
    version=$(engine_compose_version 2>/dev/null) || version=
    if engine_compose_version_supported "$version"; then
        if [[ ${1-} == interactive ]]; then printf '✅ '; fi
        printf 'compose: %s' "$version"
    else
        if [[ ${1-} == interactive ]]; then
            if [[ -n $version ]]; then printf '⚠️  '; else printf '❌ '; fi
        fi
        printf 'compose: %s (requires %s or newer)' "${version:-missing}" "$engine_compose_min_version"
    fi
    if package=$(setup_compose_package); then
        candidate=$(setup_candidate "$package") || candidate=
        printf ' (%s APT candidate %s)' "$package" "${candidate:-unknown}"
    fi
    printf '\n'
)

# $1: current plugin version, if any. Select a package only if b9r can manage it.
setup_compose_managed_package() {
    local package
    if ! package=$(setup_compose_package); then
        setup_error 'Docker is not managed by a supported package source. Install Docker Compose through its original installer'
        return
    fi
    if [[ -n $1 ]] && ! setup_package_version "$package" >/dev/null; then
        setup_error 'Docker Compose is installed outside the supported package source. Update it through its original installer'
        return
    fi
    printf '%s\n' "$package"
}

# Optional first-host plan package name (empty if no extra install approved).
# Without a plan, ask before installing. Never install an obsolete candidate.
setup_maintain_compose() (
    source "$(dirname -- "${BASH_SOURCE[0]}")/engines/docker.sh"
    local version package candidate installed
    version=$(engine_compose_version 2>/dev/null) || version=
    if engine_compose_version_supported "$version"; then
        printf 'Docker Compose %s is already compatible.\n' "$version"
        return 0
    fi
    package=$(setup_compose_managed_package "$version") || return
    if (( $# )) && [[ $package != "$1" ]]; then
        setup_error 'Docker Compose no longer matches the approved plan; rerun setup'
        return
    fi
    installed=$(setup_package_version "$package") || installed=
    setup_require_apt || return
    setup_as_root apt-get update || return
    candidate=$(setup_candidate "$package") || candidate=
    if [[ ! $candidate =~ ^[0-9][a-zA-Z0-9:~.+-]*$ ]] ||
        ! dpkg --compare-versions "${candidate#*:}" ge "$engine_compose_min_version"; then
        setup_error "no compatible $package APT candidate (need Compose $engine_compose_min_version or newer); see https://docs.docker.com/compose/install/linux/"
        return
    fi
    if [[ -n $installed ]] && ! dpkg --compare-versions "$installed" lt "$candidate"; then
        setup_error "$package is already current but the selected Docker Compose plugin is incompatible; check the CLI plugin configuration"
        return
    fi
    if (( $# )); then
        printf 'Installing Docker Compose: %s=%s\n' "$package" "$candidate"
    elif ! setup_confirm "Install $package $candidate? Package scripts may restart services." Y; then
        printf 'Skipped maintenance for Docker Compose.\n'
        return 1
    fi
    setup_apt_install "$package=$candidate" || return
    engine_require_compose
)

# Common host dependencies beyond the Debian/Ubuntu base system.
setup_host_packages=(git curl ca-certificates gnupg login openssh-client passwd python3-yaml)

# No arguments. Lists uninstalled packages for the approval plan; do not probe
# individual executables or libraries. APT resolves package dependencies.
setup_missing_host_packages() {
    local package
    for package in "${setup_host_packages[@]}"; do
        if ! setup_package_version "$package" >/dev/null; then
            printf '%s\n' "$package"
        fi
    done
}

# Args: approved missing host packages. Install them without upgrading the
# requested packages or removing existing packages.
setup_install_host_tools() {
    (( $# )) || return 0
    setup_as_root apt-get update || return
    setup_apt_install --no-upgrade "$@"
}

# No arguments. Maintain common host prerequisites on an existing setup.
setup_maintain_host_tools() {
    local missing packages=()
    setup_require_apt || return
    missing=$(setup_missing_host_packages) || return
    [[ -n $missing ]] || return 0
    mapfile -t packages <<<"$missing"
    if ! setup_confirm "Install required host packages: ${packages[*]}?" Y; then
        setup_error 'required host package installation declined'
        return
    fi
    setup_install_host_tools "${packages[@]}"
}

# $1: component name. Prints the corresponding executable name.
setup_binary() {
    case "$1" in
        gvisor) printf '%s\n' runsc ;;
        sysbox) printf '%s\n' sysbox-runc ;;
        *) printf '%s\n' "$1" ;;
    esac
}

# $1: package name. Prints the APT candidate version, or nothing if none is listed.
setup_candidate() {
    LC_ALL=C apt-cache policy "$1" 2>/dev/null |
        awk '$1 == "Candidate:" && $2 != "(none)" { print $2 }'
}

# Optional 'interactive' marks installed, externally managed or missing software.
# Runtime registration is separate from the presence of a package or executable.
setup_status() {
    local format=${1-} component binary package installed candidate version marker description
    for component in docker sysbox gvisor; do
        binary=$(setup_binary "$component")
        package=$(setup_package "$component")
        if [[ $component == sysbox ]]; then
            candidate=$setup_sysbox_release.linux
        else
            candidate=$(setup_candidate "$package") || candidate=
        fi
        if installed=$(setup_package_version "$package"); then
            description="$package $installed"
            marker='✅ '
            if [[ $format == interactive && -n $candidate ]] &&
                dpkg --compare-versions "$installed" lt "$candidate"; then
                marker='⚠️  '
            fi
        elif command -v "$binary" >/dev/null; then
            version=$("$binary" --version 2>/dev/null | sed -n '1p') || version=
            description="${version:-version unavailable} (outside managed packages)"
            marker='⚠️  '
        else
            description=missing
            marker='❌ '
        fi
        if [[ $format == interactive ]]; then printf '%s' "$marker"; fi
        printf '%s: %s' "$component" "$description"
        if [[ $component == sysbox ]]; then
            printf ' (bundled release %s)\n' "$setup_sysbox_release"
        else
            printf ' (APT candidate %s)\n' "${candidate:-unknown}"
        fi
    done
    setup_compose_status "$format"
}

# Runtime choice legend shared by initial setup and maintenance.
setup_runtime_choices() {
    printf '%s\n' \
        '  sysbox  Recommended for Docker-in-Docker; Sysbox package may restart Docker.' \
        '  runsc   gVisor; Docker-in-Docker is experimental.' \
        '  runc    Standard Docker runtime; Docker-in-Docker is best effort.'
}

# No arguments. Do not repair or remove operator-managed Sysbox automatically.
setup_sysbox_unregistered() {
    setup_error "Docker does not advertise sysbox-runc. Repair Sysbox on the Docker host, or rerun setup and select runc if you do not need Docker inside workspaces."
}

# No arguments. Requires APT and dpkg tools, plus sudo for non-root users.
setup_require_apt() {
    local executable
    for executable in apt-get apt-cache dpkg dpkg-query; do
        if ! command -v "$executable" >/dev/null; then
            setup_error 'automatic maintenance requires an APT-based Linux host'
            return
        fi
    done
    if (( EUID != 0 )) && ! command -v sudo >/dev/null; then
        setup_error 'automatic maintenance requires sudo or a root shell'
    fi
}

# Args: optional --no-upgrade, followed by package names, pins or .deb paths.
# Runs APT as root with no removals and returns its status.
setup_apt_install() {
    local options=()
    if [[ ${1-} == --no-upgrade ]]; then
        options+=("$1")
        shift
    fi
    setup_as_root env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l \
        apt-get "${options[@]}" --no-remove -o Dpkg::Options::=--force-confold install -y -- "$@"
}

# Print the official release candidate, "configured" if its repository is
# visible but APT selects another origin, or "missing" if it is not visible.
# Inspect the candidate's own version-table entry, not just any official version.
setup_gvisor_policy() {
    local policy
    policy=$(LC_ALL=C apt-cache policy runsc) || return
    awk -v url="$B9R_DEFAULT_GVISOR_APT_SOURCE_URL" '
        $1 == "Candidate:" { candidate = $2 }
        $1 == "***" { version = $2; next }
        NF == 2 && $1 ~ /^[0-9]/ && $2 ~ /^-?[0-9]+$/ { version = $1; next }
        $1 ~ /^-?[0-9]+$/ && ($2 == url || $2 == url "/") && $3 == "release/main" && $NF == "Packages" {
            configured = 1
            if (version == candidate) selected = 1
            next
        }
        $1 ~ /^-?[0-9]+$/ && $NF == "Packages" && version == candidate { other = 1 }
        END {
            if (selected && !other && candidate != "(none)") print candidate
            else if (configured) print "configured"
            else print "missing"
        }
    ' <<<"$policy"
}

# Optional 'approved' means the first-host plan approved the source and key.
# Do not replace existing files.
setup_gvisor_source() (
    local approval=${1-} stage arch policy
    local key=/etc/apt/keyrings/b9r-gvisor.gpg source=/etc/apt/sources.list.d/b9r-gvisor.list
    arch=$(dpkg --print-architecture) || return
    case "$arch" in amd64|arm64) ;; *) setup_error "gVisor packages are unavailable for $arch"; return ;; esac
    policy=$(LC_ALL=C apt-cache policy) || return
    if [[ $policy == *"$B9R_DEFAULT_GVISOR_APT_SOURCE_URL"* ||
        -e $source || -L $source || -e $key || -L $key ]]; then
        setup_error 'the gVisor APT source or key already exists. Review its configuration and APT priorities'
        return
    fi
    if [[ $approval != approved ]]; then
        setup_confirm 'Add the official gVisor APT source and its signing key?' || return 1
    fi
    if ! command -v gpg >/dev/null; then
        if [[ $approval == approved ]]; then
            setup_error 'gpg is still missing after installing the planned prerequisites; repair gnupg and rerun setup'
            return
        fi
        setup_apt_install gnupg || return
    fi
    stage=$(mktemp -d) || return
    trap 'rm -rf -- "$stage"' EXIT
    curl -fsSL --retry 3 "$B9R_DEFAULT_GVISOR_SIGNING_KEY_URL" -o "$stage/key" &&
        gpg --homedir "$stage" --batch --dearmor -o "$stage/key.gpg" "$stage/key" &&
        printf 'deb [arch=%s signed-by=%s] %s release main\n' "$arch" "$key" "$B9R_DEFAULT_GVISOR_APT_SOURCE_URL" >"$stage/source" ||
        return
    # Exclusive creation avoids replacing an existing administrator file.
    setup_as_root mkdir -p -- /etc/apt/keyrings &&
        setup_as_root bash -c '
            set -C
            umask 022
            cat "$1" >"$2" || exit
            if ! cat "$3" >"$4"; then rm -- "$2"; exit 1; fi
        ' b9r-gvisor "$stage/key.gpg" "$key" "$stage/source" "$source"
)

# No arguments. Downloads, verifies, and installs the architecture-specific
# package for $setup_sysbox_release. Returns nonzero on failure.
setup_sysbox_install() (
    local arch digest stage package
    arch=$(dpkg --print-architecture) || return
    case "$arch" in
        amd64) digest=$B9R_DEFAULT_SYSBOX_AMD64_SHA256 ;;
        arm64) digest=$B9R_DEFAULT_SYSBOX_ARM64_SHA256 ;;
        *) setup_error "Sysbox release packages are unavailable for $arch"; return ;;
    esac
    package="sysbox-ce_${setup_sysbox_release}.linux_$arch.deb"
    stage=$(mktemp -d -- /tmp/b9r-sysbox.XXXXXXXX) || return
    trap 'rm -rf -- "$stage"' EXIT
    if [[ -n ${B9R_SYSBOX_PACKAGE-} ]]; then
        cp -- "$B9R_SYSBOX_PACKAGE" "$stage/$package" || return
    else
        curl -fsSL --retry 3 "$B9R_DEFAULT_SYSBOX_DOWNLOAD_BASE/v$setup_sysbox_release/$package" \
            -o "$stage/$package" || return
    fi
    (cd -- "$stage" && printf '%s  %s\n' "$digest" "$package" | sha256sum --check) &&
        # Give _apt traversal and read access to the verified public package.
        chmod 0711 -- "$stage" &&
        chmod 0644 -- "$stage/$package" &&
        setup_apt_install "$stage/$package"
)

# $1: component; $2: automatic, explicit, or approved (first-host gVisor plan).
# Explicit/approved modes reject binaries managed outside APT.
setup_maintain_package() {
    local component=$1 mode=$2 package binary installed= candidate= action=Install default=Y
    package=$(setup_package "$component")
    binary=$(setup_binary "$component")
    installed=$(setup_package_version "$package") || installed=
    if [[ -z $installed ]] && command -v "$binary" >/dev/null; then
        if [[ $mode != automatic ]]; then
            setup_error "$binary is managed outside the supported packages. Use its original installer"
            return
        fi
        return 0
    fi
    if [[ $component == sysbox ]]; then
        candidate="$setup_sysbox_release.linux"
    else
        setup_require_apt || return
        setup_as_root apt-get update || return
        if [[ $component == gvisor ]]; then
            candidate=$(setup_gvisor_policy) || return
            if [[ $candidate == missing ]]; then
                printf 'Prefer the official gVisor release APT source over distribution packages.\n'
                setup_gvisor_source "$mode" || return
                setup_as_root apt-get update || return
                candidate=$(setup_gvisor_policy) || return
            fi
            if [[ $candidate == configured || $candidate == missing ||
                ! $candidate =~ ^[0-9][a-zA-Z0-9:~.+-]*$ ]]; then
                setup_error 'APT does not select a runsc candidate from the official gVisor release source. Review APT priorities'
                return
            fi
        else
            candidate=$(setup_candidate "$package") || candidate=
        fi
    fi
    if [[ -z $candidate ]]; then
        if [[ -n $installed && $mode == automatic ]]; then return 0; fi
        setup_error "no candidate for $component is available from the supported package source"
        return
    fi
    if [[ -n $installed ]] && ! dpkg --compare-versions "$installed" lt "$candidate"; then
        printf '%s is already at %s\n' "$component" "$installed"
        return
    fi
    if [[ $component == sysbox ]]; then setup_require_apt || return; fi
    if [[ -n $installed ]]; then
        action=Update
        default=N
    fi
    if [[ $mode == approved ]]; then
        printf '%s package: %s=%s\n' "$action" "$package" "$candidate"
    elif ! setup_confirm "$action $package $candidate? Package scripts may restart services and interrupt running workloads. Runtime packages may register runtimes and add missing Docker settings." "$default"; then
        printf 'Skipped maintenance for %s.\n' "$component"
        # A gVisor setup must not continue with a distribution candidate after
        # the operator declines the official package transaction.
        if [[ $component == gvisor ]]; then return 1; fi
        return 0
    fi
    if [[ $component == sysbox ]]; then
        setup_as_root apt-get update && setup_sysbox_install
    else
        if [[ $component == gvisor && $(setup_gvisor_policy) != "$candidate" ]]; then
            setup_error 'the official gVisor APT candidate changed after approval; rerun setup'
            return
        fi
        setup_apt_install "$package=$candidate"
    fi
}

# Maintain Docker Buildx even if Docker itself is already current.
# Never add distro packages to an externally managed Docker installation.
setup_maintain() {
    local package
    if [[ $1 == compose ]]; then
        setup_maintain_compose
        return
    fi

    if [[ $1 == docker ]] && ! command -v docker >/dev/null &&
        ! setup_package_version docker.io >/dev/null && ! setup_package_version docker-ce >/dev/null; then
        setup_install_docker
        return
    fi
    setup_maintain_package "$@" || return
    if [[ $1 == docker ]]; then
        package=$(setup_package docker) || return
        if setup_package_version "$package" >/dev/null; then
            setup_maintain_buildx "$package" || return
        elif command -v docker >/dev/null && ! setup_buildx_available; then
            printf 'Docker Buildx is unavailable; install it through the original Docker installer.\n' >&2
        fi
    fi
}

# Optional 'approved' means registration/reload was in the first-host plan.
# Register only when runsc is absent on the verified active local service.
setup_register_gvisor() {
    local selected local_id status
    if setup_with_docker_group bash -c '
        source "$1/lib/engines/docker.sh"
        engine_has_runtime runsc
    ' b9r-gvisor "$B9R_ROOT"; then
        return 0
    else
        status=$?
    fi
    if (( status != 1 )); then return "$status"; fi
    selected=$(setup_with_docker_group docker info --format '{{.ID}}') || return
    local_id=$(setup_as_root env -u DOCKER_HOST -u DOCKER_CONTEXT \
        docker --host unix:///var/run/docker.sock info --format '{{.ID}}') || return
    if [[ -z $selected || $selected != "$local_id" ]] || ! systemctl is-active --quiet docker; then
        setup_error 'register runsc on the selected Docker host before retrying setup'
        return
    fi
    if [[ ${1-} == approved ]]; then
        printf 'Registering runsc and reloading the local Docker service.\n'
    elif ! setup_confirm 'Register runsc in the local Docker config and reload the Docker service?'; then
        return 0
    fi
    setup_as_root runsc install --clobber=false &&
        setup_as_root systemctl reload docker
}
