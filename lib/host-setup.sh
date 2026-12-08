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

setup_gvisor_source() (
    local stage arch key=/etc/apt/keyrings/b9r-gvisor.gpg source=/etc/apt/sources.list.d/b9r-gvisor.list
    arch=$(dpkg --print-architecture) || return
    case "$arch" in amd64|arm64) ;; *) setup_error "gVisor packages are unavailable for $arch"; return ;; esac
    if [[ -e $source || -L $source || -e $key || -L $key ]]; then
        setup_error 'the gVisor APT source or key already exists. Review the existing source and refresh APT'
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
        if [[ -z $candidate && $component == gvisor && -z $installed ]]; then
            setup_gvisor_source || return
            setup_as_root apt-get update || return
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
    if engine_has_runtime runsc; then return 0; else status=$?; fi
    if (( status != 1 )); then return "$status"; fi
    selected=$(engine_info --format '{{.ID}}') || return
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
