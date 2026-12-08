#!/usr/bin/env bash

setup_sysbox_release=0.7.2

setup_error() { printf 'b9r setup: %s\n' "$*" >&2; return 1; }

setup_confirm() {
    local answer default=${2-N} choices=y/N
    if [[ $default == Y ]]; then choices=Y/n; fi
    printf '%s [%s] ' "$1" "$choices" >&"$prompt_fd"
    IFS= read -r -u "$prompt_fd" answer || return 1
    answer=${answer:-$default}
    [[ $answer == [yY] || $answer == [yY][eE][sS] ]]
}

setup_as_root() {
    if (( EUID == 0 )); then "$@"; else sudo -- "$@"; fi
}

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

setup_docker_access() {
    local error socket=/var/run/docker.sock type owner group gid permissions user groups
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
        if ! setup_confirm "Add $user to the local docker group? This grants root-level access to Docker."; then
            setup_error "Docker access was declined for $user"
            return
        fi
        if ! command -v sudo >/dev/null; then
            setup_error 'adding the docker group requires sudo'
            return
        fi
        setup_as_root usermod -aG docker -- "$user" || return
    fi

    setup_docker_group=true
    if ! command -v sg >/dev/null || ! setup_with_docker_group docker info >/dev/null; then
        setup_error 'sign out and back in or run newgrp docker, then rerun b9r setup'
        return
    fi
    printf 'Setup can now access Docker. Run newgrp docker or sign in again to activate the group in your shell.\n'
}

setup_podman_access() {
    local user uids gids
    if (( EUID != 0 )) && [[ -z ${CONTAINER_HOST-} && -z ${CONTAINER_CONNECTION-} ]]; then
        if ! command -v newuidmap >/dev/null || ! command -v newgidmap >/dev/null; then
            if ! setup_confirm 'Install uidmap for local rootless Podman?' Y; then
                setup_error 'install uidmap to use rootless Podman'
                return
            fi
            setup_require_apt && setup_as_root apt-get update && setup_apt_install uidmap || return
        fi
        if command -v getsubids >/dev/null; then
            user=$(id -un) || return
            uids=$(getsubids "$user" 2>/dev/null) || uids=
            gids=$(getsubids -g "$user" 2>/dev/null) || gids=
            if [[ -z $uids || -z $gids ]]; then
                setup_error "rootless Podman needs subordinate UID and GID ranges for $user. Have the administrator assign ranges that do not overlap existing assignments"
                return
            fi
        fi
    fi
    if ! podman info >/dev/null; then
        setup_error 'podman info failed for this user. Check the selected Podman connection or local rootless setup'
    fi
}

setup_package_version() {
    local status version
    read -r status version < <(dpkg-query -W -f='${db:Status-Status} ${Version}\n' "$1" 2>/dev/null) ||
        return 1
    [[ $status == installed ]] && printf '%s\n' "$version"
}

setup_package() {
    case "$1" in
        docker)
            if setup_package_version docker-ce >/dev/null; then
                printf '%s\n' docker-ce
            else
                printf '%s\n' docker.io
            fi ;;
        podman) printf '%s\n' podman ;;
        gvisor) printf '%s\n' runsc ;;
        sysbox) printf '%s\n' sysbox-ce ;;
    esac
}

setup_binary() {
    case "$1" in
        gvisor) printf '%s\n' runsc ;;
        sysbox) printf '%s\n' sysbox-runc ;;
        *) printf '%s\n' "$1" ;;
    esac
}

setup_candidate() {
    LC_ALL=C apt-cache policy "$1" 2>/dev/null |
        awk '$1 == "Candidate:" && $2 != "(none)" { print $2 }'
}

setup_status() {
    local component binary package installed candidate version
    for component in docker podman sysbox gvisor; do
        binary=$(setup_binary "$component")
        package=$(setup_package "$component")
        if installed=$(setup_package_version "$package"); then
            printf '%s: %s %s' "$component" "$package" "$installed"
        elif command -v "$binary" >/dev/null; then
            installed=
            version=$("$binary" --version 2>/dev/null | sed -n '1p') || version=
            printf '%s: %s (outside managed packages)' "$component" "${version:-version unavailable}"
        else
            installed=
            printf '%s: missing' "$component"
        fi
        if [[ $component == sysbox ]]; then
            printf ' (bundled release %s)\n' "$setup_sysbox_release"
        else
            candidate=$(setup_candidate "$package") || candidate=
            printf ' (APT candidate %s)\n' "${candidate:-unknown}"
        fi
    done
}

setup_require_apt() {
    if ! command -v apt-get >/dev/null || ! command -v dpkg >/dev/null; then
        setup_error 'automatic maintenance requires an APT-based Linux host'
        return
    fi
    if (( EUID != 0 )) && ! command -v sudo >/dev/null; then
        setup_error 'automatic maintenance requires sudo or a root shell'
    fi
}

setup_apt_install() {
    setup_as_root env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l \
        apt-get --no-remove -o Dpkg::Options::=--force-confold install -y -- "$@"
}

setup_require_empty_local_docker() {
    local containers
    if ! command -v dockerd >/dev/null && [[ ! -S /var/run/docker.sock ]]; then
        return 0
    fi
    # Vendor runtime packages may reload or restart the local rootful daemon.
    containers=$(setup_as_root env -u DOCKER_HOST -u DOCKER_CONTEXT \
        docker --host unix:///var/run/docker.sock ps --all --quiet) ||
        { setup_error 'could not inspect the local Docker daemon. Vendor runtime maintenance was deferred'; return; }
    if [[ -n $containers ]]; then
        setup_error 'the local Docker daemon has containers. Use the vendor maintenance procedure to preserve them'
    fi
}

setup_gvisor_needs_new_candidate() {
    # Debian #1102747 affects older distro builds of runsc.
    local version=$1
    [[ -z $version ]] ||
        { [[ $version == 0.0~* ]] && dpkg --compare-versions "$version" lt '0.0~20261026.0-1'; }
}

setup_gvisor_source() (
    local stage arch policy key=/etc/apt/keyrings/b9r-gvisor.gpg source=/etc/apt/sources.list.d/b9r-gvisor.list
    arch=$(dpkg --print-architecture) || return
    case "$arch" in amd64|arm64) ;; *) setup_error "gVisor packages are unavailable for $arch"; return ;; esac
    policy=$(LC_ALL=C apt-cache policy runsc) || return
    if [[ $policy == *https://storage.googleapis.com/gvisor/releases* ||
        -e $source || -L $source || -e $key || -L $key ]]; then
        setup_error 'the gVisor APT source or key already exists. Review its configuration and APT priorities'
        return
    fi
    setup_confirm 'Add the official gVisor APT source and its signing key?' || return 1
    if ! command -v gpg >/dev/null; then
        setup_apt_install gnupg || return
    fi
    stage=$(mktemp -d) || return
    trap 'rm -rf -- "$stage"' EXIT
    curl -fsSL --retry 3 https://gvisor.dev/archive.key -o "$stage/key" &&
        gpg --homedir "$stage" --batch --dearmor -o "$stage/key.gpg" "$stage/key" &&
        printf 'deb [arch=%s signed-by=%s] https://storage.googleapis.com/gvisor/releases release main\n' "$arch" "$key" >"$stage/source" ||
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

setup_sysbox_install() (
    local arch digest stage package
    arch=$(dpkg --print-architecture) || return
    case "$arch" in
        amd64) digest=50cde0e1124c2f028792ca66ab6b3949730ec38768dca1ef93d669802275ddd9 ;;
        arm64) digest=b565c1ae4fbd4df4892e771edf121e4308db5b4699402b45768d00cda52ea2e9 ;;
        *) setup_error "Sysbox release packages are unavailable for $arch"; return ;;
    esac
    package="sysbox-ce_${setup_sysbox_release}.linux_$arch.deb"
    stage=$(mktemp -d -- /tmp/b9r-sysbox.XXXXXXXX) || return
    trap 'rm -rf -- "$stage"' EXIT
    curl -fsSL --retry 3 "https://github.com/nestybox/sysbox/releases/download/v$setup_sysbox_release/$package" \
        -o "$stage/$package" &&
        (cd -- "$stage" && printf '%s  %s\n' "$digest" "$package" | sha256sum --check) &&
        # Give _apt traversal and read access to the verified public package.
        chmod 0711 -- "$stage" &&
        chmod 0644 -- "$stage/$package" &&
        setup_apt_install "$stage/$package"
)

setup_maintain() {
    local component=$1 mode=$2 package binary installed= candidate= action=Install default=Y
    package=$(setup_package "$component")
    binary=$(setup_binary "$component")
    installed=$(setup_package_version "$package") || installed=
    if [[ -z $installed ]] && command -v "$binary" >/dev/null; then
        if [[ $mode == explicit ]]; then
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
        candidate=$(setup_candidate "$package") || candidate=
        if [[ $component == gvisor ]] &&
            setup_gvisor_needs_new_candidate "$candidate" &&
            setup_gvisor_needs_new_candidate "$installed"; then
            if [[ -n $candidate ]]; then
                printf 'Debian runsc %s predates the fix for the network namespace startup error (Debian #1102747).\n' "$candidate"
            fi
            setup_gvisor_source || return
            setup_as_root apt-get update || return
            candidate=$(setup_candidate "$package") || candidate=
            if setup_gvisor_needs_new_candidate "$candidate"; then
                setup_error 'APT has no newer runsc candidate. Review the official gVisor source and APT priorities'
                return
            fi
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
    setup_require_apt || return
    if [[ -n $installed ]]; then
        action=Update
        default=N
    fi
    if ! setup_confirm "$action $package $candidate? Package scripts may restart services and interrupt running workloads. Runtime packages may register runtimes and add missing Docker settings." "$default"; then
        printf 'Skipped maintenance for %s.\n' "$component"
        return 0
    fi
    case "$component" in
        sysbox|gvisor) setup_require_empty_local_docker || return ;;
    esac
    if [[ $component == sysbox ]]; then
        setup_as_root apt-get update && setup_sysbox_install
    else
        setup_apt_install "$package=$candidate"
    fi
}

setup_register_gvisor() {
    local selected local_id status
    if setup_with_docker_group bash -c '
        source "$1/lib/engines/docker.sh"
        engine_has_runtime runsc
    ' b9r-gvisor "$root"; then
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
    if ! setup_confirm 'Register runsc in the local Docker config and reload the Docker service?'; then
        return 0
    fi
    setup_require_empty_local_docker &&
        setup_as_root runsc install --clobber=false &&
        setup_as_root systemctl reload docker
}
