#!/usr/bin/env bash
# Apply only the APT-host plan already confirmed by install.sh.
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
source "$root/lib/host-setup.sh"

# No arguments. Confirms the effective Podman backend is local and rootless.
apt_require_local_podman() {
    local info
    if ! info=$(podman info --format '{{.Host.Security.Rootless}} {{.Host.ServiceIsRemote}}') ||
        [[ $info != 'true false' ]]; then
        setup_error 'the Podman client did not select a working local rootless engine'
    fi
}

# $1: architecture; $2: Sysbox release; $3: user; $4: engine; $5: runtime;
# $6/$7: optional engine/uidmap pins (empty for none); $8: existing Docker ID and
# default runtime (empty for a new engine); $9: install Sysbox (true/false).
apt_apply() {
    local arch=$1 release=$2 user=$3 engine=$4 runtime=$5 pin=$6 uidmap_pin=$7
    local expected_docker=$8 install_sysbox=$9 setup_docker_group=false current_docker executable
    local format='{{if .ServerVersion}}{{.ID}} {{.DefaultRuntime}}{{end}}'
    if (( EUID == 0 )) || [[ $arch != "$(dpkg --print-architecture)" || $user != "$(id -un)" ||
        -e $root/config.sh || -L $root/config.sh || ( $install_sysbox != true && $install_sysbox != false ) ]]; then
        setup_error 'the host or configuration changed after approval'
        return
    fi
    case "$engine/$runtime" in
        docker/sysbox|docker/builtin|docker/gvisor)
            if [[ -n $uidmap_pin || ${DOCKER_HOST+x} || ${DOCKER_CONTEXT+x} ||
                ( $install_sysbox == true && ( $runtime != sysbox || $release != "$setup_sysbox_release" ) ) ]]; then
                setup_error 'the Docker environment or runtime release does not match the approved plan'
                return
            fi
            if [[ -n $expected_docker ]]; then
                if [[ -n $pin || $(docker context show) != default ||
                    $(docker info --format "$format") != "$expected_docker" ]]; then
                    setup_error 'the selected Docker daemon or its default runtime changed after approval'
                    return
                fi
            else
                if [[ ! $pin =~ ^docker\.io=[0-9][a-zA-Z0-9:~.+-]*$ || $runtime == gvisor ||
                    $(LC_ALL=C stat -Lc '%F' -- /var/run/docker.sock 2>/dev/null) == socket ]]; then
                    setup_error 'the Docker package or local engine state does not match the approved plan'
                    return
                fi
                for executable in docker dockerd sysbox-runc; do
                    if command -v "$executable" >/dev/null; then
                        setup_error "$executable appeared after approval; rerun setup to review the current host state"
                        return
                    fi
                done
                setup_apt_install "$pin" || return
                if [[ $(docker context show) != default ]]; then
                    setup_error 'the new Docker client did not select the default local context'
                    return
                fi
                expected_docker=$(setup_as_root env -u DOCKER_HOST -u DOCKER_CONTEXT \
                    docker --host unix:///var/run/docker.sock info --format "$format") || return
                if [[ -z $expected_docker ]]; then
                    setup_error 'could not read the new Docker daemon or its default runtime'
                    return
                fi
            fi
            if [[ $install_sysbox == true ]]; then
                # The vendor package may require a restart and refuse to proceed with containers.
                # Never remove any existing container to satisfy that prerequisite.
                setup_require_empty_local_docker && setup_sysbox_install || return
            fi
            if [[ -n $pin ]]; then setup_docker_access "$user" || return; fi
            current_docker=$(setup_with_docker_group docker info --format "$format") || return
            if [[ $current_docker != "$expected_docker" ]]; then
                setup_error 'the Docker daemon or its default runtime changed; setup verification was stopped'
                return
            fi ;;
        podman/builtin)
            if [[ ( -n $pin && ! $pin =~ ^podman=[0-9][a-zA-Z0-9:~.+-]*$ ) ||
                -n $expected_docker || $install_sysbox != false ||
                ( -n $uidmap_pin && ! $uidmap_pin =~ ^uidmap=[0-9][a-zA-Z0-9:~.+-]*$ ) ||
                ${CONTAINER_HOST+x} || ${CONTAINER_CONNECTION+x} ]]; then
                setup_error 'the Podman package or local engine state does not match the approved plan'
                return
            fi
            local packages=()
            if [[ -z $pin ]]; then
                apt_require_local_podman || return
            elif command -v podman >/dev/null; then
                setup_error 'Podman appeared after approval; rerun setup to review the current host state'
                return
            else
                packages+=("$pin")
            fi
            if [[ -n $uidmap_pin ]]; then packages+=("$uidmap_pin"); fi
            if (( ${#packages[@]} )); then setup_apt_install "${packages[@]}" || return; fi
            if [[ -n $pin ]]; then apt_require_local_podman || return; fi
            setup_podman_access check || return ;;
        *)
            setup_error 'unsupported planned backend'
            return ;;
    esac
    setup_with_docker_group env B9R_ENGINE="$engine" B9R_RUNTIME="$runtime" "$root/b9r" setup --check
}

if (( $# != 9 )); then
    setup_error 'this helper requires the plan approved by install.sh'
    exit 2
fi
apt_apply "$@"
