#!/usr/bin/env bash
# Apply only the fresh-host plan already confirmed by install.sh.
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
source "$root/lib/host-setup.sh"

# $1: planned architecture; $2: Sysbox release; $3: Docker group account;
# $4: pinned Docker package. Does not prompt for new changes.
wsl_apply() {
    local arch=$1 release=$2 user=$3 docker_pin=$4 setup_docker_group=false
    local executable
    if (( EUID == 0 )) || [[ $arch != "$(dpkg --print-architecture)" ||
        $release != "$setup_sysbox_release" || $user != "$(id -un)" ||
        ! $docker_pin =~ ^docker\.io=[0-9][a-zA-Z0-9:~.+-]*$ ]]; then
        setup_error 'the host or checked-out release does not match the approved installation plan'
        return
    fi
    if [[ -e $root/config.sh || -L $root/config.sh || ${DOCKER_HOST+x} || ${DOCKER_CONTEXT+x} ||
        $(LC_ALL=C stat -Lc '%F' -- /var/run/docker.sock 2>/dev/null) == socket ]]; then
        setup_error 'the local Docker or configuration state changed after approval'
        return
    fi
    for executable in docker dockerd sysbox-runc; do
        if command -v "$executable" >/dev/null; then
            setup_error "$executable appeared after approval; rerun setup to review the current host state"
            return
        fi
    done

    setup_apt_install "$docker_pin" || return
    if [[ $(docker context show) != default ]]; then
        setup_error 'the new Docker client did not select the default local context'
        return
    fi
    # Vendor package hooks can restart Docker; check the real daemon immediately before maintenance.
    setup_require_empty_local_docker && setup_sysbox_install || return
    setup_docker_access "$user" || return
    setup_with_docker_group env B9R_ENGINE=docker B9R_RUNTIME=sysbox "$root/b9r" setup --check
}

if (( $# != 4 )); then
    setup_error 'this helper requires the plan approved by install.sh'
    exit 2
fi
wsl_apply "$@"
