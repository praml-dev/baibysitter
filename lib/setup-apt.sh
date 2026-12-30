#!/usr/bin/env bash
# First-host Debian/Ubuntu plan. Sourced only by interactive b9r setup.

# $1: package name. Prints a version pin or returns nonzero if unavailable.
apt_package_pin() {
    local version
    if ! version=$(setup_candidate "$1") || [[ ! $version =~ ^[0-9][a-zA-Z0-9:~.+-]*$ ]]; then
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

# Prints the Compose package to plan, or nothing if the plugin is compatible.
apt_compose_plan() (
    source "$(dirname -- "${BASH_SOURCE[0]}")/engines/docker.sh"
    local version
    version=$(engine_compose_version 2>/dev/null) || version=
    if engine_compose_version_supported "$version"; then return 0; fi
    setup_compose_managed_package "$version"
)

# No arguments. Plans only the selected backend; repeats before each summary.
apt_backend_plan() {
    local info id default runtimes wanted buildx_package docker_package
    local simulation=()
    apt_install_docker=false apt_buildx_pin= apt_docker_state= apt_runtime_install=false
    apt_engine_action= apt_runtime_action= apt_access= apt_docker_source= apt_compose_package=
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
                apt_engine_action='Reuse installed Docker without upgrading the engine'
                apt_compose_package=$(apt_compose_plan) || return
            else
                setup_docker_fresh_host || return
                apt_docker_source=$(setup_docker_platform) || return
                apt_install_docker=true
                apt_engine_action='Install official Docker Engine, Buildx and Compose'
                apt_access="Add $apt_user to the local docker group if needed (root-level host access)"
            fi
            # Existing Docker is not upgraded or converted. Maintain a missing
            # Buildx only through the installed engine's package family.
            if [[ $apt_install_docker == false ]] && ! setup_buildx_available; then
                docker_package=$(setup_package docker) || return
                if setup_package_version "$docker_package" >/dev/null; then
                    buildx_package=$(setup_buildx_package "$docker_package") || return
                    apt_buildx_pin=$(apt_package_pin "$buildx_package") || return
                    apt_engine_action='Reuse installed Docker; install Buildx'
                else
                    printf 'b9r: Docker Buildx is unavailable; install it through the original Docker installer.\n' >&2
                fi
            fi
            case "$apt_runtime" in
                runc) apt_runtime_action='Use the runc runtime for new workspaces' ;;
                runsc)
                    if [[ " ${runtimes-} " == *" runsc "* ]] &&
                        ! setup_package_version runsc >/dev/null; then
                        apt_runtime_action='Reuse registered gVisor managed outside APT'
                    elif command -v runsc >/dev/null && ! setup_package_version runsc >/dev/null; then
                        printf 'b9r: runsc is managed outside APT. Register it on the local Docker host and retry.\n' >&2
                        return 1
                    else
                        case "$apt_arch" in amd64|arm64) ;; *)
                            printf 'b9r: gVisor is unavailable for %s\n' "$apt_arch" >&2
                            return 1 ;;
                        esac
                        apt_runtime_install=true
                        apt_runtime_action='Install or update gVisor from its official signed APT release source; may restart Docker'
                    fi ;;
                sysbox)
                    wanted=sysbox-runc
                    if [[ " ${runtimes-} " == *" $wanted "* ]]; then
                        apt_runtime_action="Use the registered $wanted runtime for new workspaces only"
                    elif command -v sysbox-runc >/dev/null; then
                        setup_sysbox_unregistered
                        return 1
                    else
                        case "$apt_arch" in amd64|arm64) ;; *)
                            printf 'b9r: Sysbox is unavailable for %s\n' "$apt_arch" >&2
                            return 1 ;;
                        esac
                        apt_runtime_install=true
                        apt_runtime_action="Install Sysbox $setup_sysbox_release ($apt_arch, checksum verified); may restart Docker"
                    fi ;;
            esac ;;
    esac
    if [[ -n $apt_buildx_pin ]]; then simulation+=("$apt_buildx_pin"); fi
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
    local answer ready selection packages services access missing docker_url docker_suite docker_arch
    setup_require_apt || return
    missing=$(setup_missing_host_packages) || return
    apt_host_packages=()
    if [[ -n $missing ]]; then mapfile -t apt_host_packages <<<"$missing"; fi
    apt_arch=$(dpkg --print-architecture) || return
    apt_user=$(id -un) || return
    while :; do
        printf '\nBaibysitter | Debian / Ubuntu install plan\n\n' >&"$prompt_fd"
        ready=false
        if apt_backend_plan >&"$prompt_fd" 2>&"$prompt_fd"; then ready=true; fi
        {
            printf '  %-13s %s\n' 'Engine' "$apt_engine" '1 Runtime' "$apt_runtime"
            if [[ $ready == true ]]; then
                packages=("${apt_host_packages[@]}")
                if [[ $apt_install_docker == true ]]; then
                    packages+=("${setup_docker_packages[@]}")
                fi
                [[ -z $apt_buildx_pin ]] || packages+=("$apt_buildx_pin")
                [[ -z $apt_compose_package ]] || packages+=("$apt_compose_package")
                services='No package or runtime changes planned'
                if (( ${#packages[@]} )) || [[ $apt_runtime_install == true ]]; then
                    services='⚠️  Package scripts may start or restart services; Baibysitter will not remove existing containers'
                fi
                printf '  %-13s %s\n' Engine "$apt_engine_action" Runtime "$apt_runtime_action"
                if (( ${#packages[@]} )) || [[ $apt_runtime == runsc && $apt_runtime_install == true ]]; then
                    printf '  APT packages:\n'
                    if (( ${#packages[@]} )); then printf '    %s\n' "${packages[@]}"; fi
                    if [[ $apt_runtime == runsc && $apt_runtime_install == true ]]; then
                        printf '    runsc (official release candidate)\n'
                    fi
                    printf '    plus dependencies\n'
                else
                    printf '  APT packages: none\n'
                fi
                if [[ $apt_install_docker == true ]]; then
                    read -r docker_url docker_suite docker_arch <<<"$apt_docker_source"
                    printf '  Docker: Add the official APT source (%s %s stable, %s) and its signing key if missing.\n' \
                        "$docker_url" "$docker_suite" "$docker_arch"
                fi
                if [[ $apt_runtime == runsc && $apt_runtime_install == true ]]; then
                    printf '  gVisor: Add the official APT source (%s release main) and its signing key if missing.\n' \
                        "$B9R_DEFAULT_GVISOR_APT_SOURCE_URL"
                    printf '  gVisor: Register runsc in local Docker and reload the service if needed.\n'
                fi
                if [[ $apt_install_docker == true || -n $apt_compose_package ||
                    ( $apt_runtime == runsc && $apt_runtime_install == true ) ]]; then
                    printf '  ℹ️  APT metadata will be refreshed. Setup will show validated package versions before installing them.\n'
                fi
                access=$apt_access
                if [[ $apt_install_docker == true ]]; then access="⚠️  $access"; fi
                printf '  %-13s %s\n' Services "$services" Access "$access"
            else
                printf '  ❌ This selection cannot be applied. Change the runtime or abort.\n'
            fi
            printf '  %-13s %s\n' \
                Checkout "$B9R_ROOT" \
                Command "$setup_link_description" \
                PATH "$setup_path_change" \
                Verification 'Start and remove a test workspace, then save defaults'
            if [[ $ready == true ]]; then
                printf '\n  y  Apply this plan (no further package confirmations; sudo may ask for your password)\n'
            fi
            printf '  n  Abort (also Enter). No changes have been applied.\n'
            printf 'Choice [1/y/N]: '
        } >&"$prompt_fd"
        IFS= read -r -u "$prompt_fd" answer || { setup_error 'setup declined; nothing was installed'; return 1; }
        case "${answer,,}" in
            1)
                setup_runtime_choices >&"$prompt_fd"
                selection=$(apt_choose 'Change runtime' sysbox runc runsc) || { setup_error 'setup declined; nothing was installed'; return 1; }
                if [[ -n $selection ]]; then apt_runtime=$selection; fi ;;
            y|yes)
                if [[ $ready == true ]]; then return 0; fi ;;
            ''|n|no) { setup_error 'setup declined; nothing was installed'; return 1; } ;;
            *) printf 'Choose 1, y, or n.\n' >&"$prompt_fd" ;;
        esac
    done
}

# $1: architecture; $2: Sysbox release; $3: user; $4: engine; $5: runtime;
# $6: install Docker (true/false); $7: existing Docker ID and default runtime;
# $8: maintain the runtime (true/false); $9: optional Buildx version pin;
# $10: planned official Docker URL, suite and architecture (fresh Docker only).
apt_apply() {
    local arch=$1 release=$2 user=$3 engine=$4 runtime=$5 install_docker=$6
    local expected_docker=$7 maintain_runtime=$8 buildx_pin=$9 docker_source=${10}
    local current_docker docker_package buildx_package
    local format='{{if .ServerVersion}}{{.ID}} {{.DefaultRuntime}}{{end}}'
    if (( EUID == 0 )) || [[ $arch != "$(dpkg --print-architecture)" || $user != "$(id -un)" ||
        -e $B9R_ROOT/config.sh || -L $B9R_ROOT/config.sh || ( $maintain_runtime != true && $maintain_runtime != false ) ||
        ( $install_docker != true && $install_docker != false ) ]]; then
        setup_error 'the host or configuration changed after approval'
        return
    fi
    case "$engine/$runtime" in
        docker/sysbox|docker/runc|docker/runsc)
            if [[ ${DOCKER_HOST+x} || ${DOCKER_CONTEXT+x} ||
                ( $maintain_runtime == true && $runtime != sysbox && $runtime != runsc ) ||
                ( $maintain_runtime == true && $runtime == sysbox && $release != "$setup_sysbox_release" ) ]]; then
                setup_error 'the Docker environment or runtime release does not match the approved plan'
                return
            fi
            if [[ -n $buildx_pin ]]; then
                [[ $install_docker == false && -n $expected_docker ]] ||
                    { setup_error 'Buildx package does not match the approved plan'; return; }
                docker_package=$(setup_package docker) || return
                setup_package_version "$docker_package" >/dev/null ||
                    { setup_error 'Docker package ownership changed after approval'; return; }
                buildx_package=$(setup_buildx_package "$docker_package") || return
                if [[ ${buildx_pin%%=*} != "$buildx_package" ||
                    ! ${buildx_pin#*=} =~ ^[0-9][a-zA-Z0-9:~.+-]*$ ]]; then
                    setup_error 'Buildx package does not match the approved Docker package family'
                    return
                fi
            fi
            if [[ -n $expected_docker ]]; then
                if [[ $install_docker != false || $(docker context show) != default ||
                    $(docker info --format "$format") != "$expected_docker" ]]; then
                    setup_error 'the selected Docker daemon or its default runtime changed after approval'
                    return
                fi
                if [[ -n $buildx_pin ]]; then
                    setup_apt_install "$buildx_pin" || return
                    if [[ $(docker info --format "$format") != "$expected_docker" ]]; then
                        setup_error 'the Docker daemon or its default runtime changed during Buildx maintenance'
                        return
                    fi
                fi
            else
                if [[ $install_docker != true || -n $buildx_pin ]] || command -v sysbox-runc >/dev/null; then
                    setup_error 'the Docker package or local engine state does not match the approved plan'
                    return
                fi
                setup_install_docker approved "$docker_source" || return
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
            if [[ -n $buildx_pin ]] && ! setup_buildx_available; then
                setup_error 'Docker Buildx is still unavailable; check the Docker CLI plugin configuration'
                return
            fi
            if [[ $maintain_runtime == true ]]; then
                # Vendor packages may restart Docker; never remove existing
                # containers to make an installation succeed.
                if [[ $runtime == sysbox ]]; then
                    setup_sysbox_install || return
                else
                    setup_maintain_package gvisor approved || return
                    if ! command -v runsc >/dev/null; then
                        setup_error 'gVisor was not installed; setup stopped'
                        return
                    fi
                fi
            fi
            if [[ $install_docker == true ]]; then setup_docker_access "$user" || return; fi
            current_docker=$(setup_with_docker_group docker info --format "$format") || return
            if [[ $current_docker != "$expected_docker" ]]; then
                setup_error 'the Docker daemon or its default runtime changed; setup verification was stopped'
                return
            fi
            if [[ $runtime == runsc && $maintain_runtime == true ]]; then
                setup_register_gvisor approved || return
                current_docker=$(setup_with_docker_group docker info --format "$format") || return
                if [[ $current_docker != "$expected_docker" ]]; then
                    setup_error 'the Docker daemon or its default runtime changed; setup verification was stopped'
                    return
                fi
            fi ;;
        *)
            setup_error 'unsupported planned backend'
            return ;;
    esac
    export B9R_ENGINE="$engine" B9R_RUNTIME="$runtime"
}

# No arguments. Shows and applies the first-host plan using setup's terminal.
# Keeps Docker group access in the caller for the workspace smoke test.
setup_first_install() {
    local apt_arch apt_user apt_engine=$B9R_ENGINE apt_runtime=$B9R_RUNTIME
    local apt_install_docker apt_buildx_pin apt_docker_state apt_runtime_install
    local apt_engine_action apt_runtime_action apt_access apt_docker_source apt_compose_package apt_host_packages=()
    b9r_validate_backend "$apt_engine" "$apt_runtime" || return
    apt_plan || return
    printf '⌛ Applying the approved host setup plan…\n'
    setup_install_host_tools "${apt_host_packages[@]}" || return
    apt_apply "$apt_arch" "$setup_sysbox_release" "$apt_user" "$apt_engine" "$apt_runtime" \
        "$apt_install_docker" "$apt_docker_state" "$apt_runtime_install" "$apt_buildx_pin" "$apt_docker_source" || return
    setup_maintain_compose "$apt_compose_package"
}
