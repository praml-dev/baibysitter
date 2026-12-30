#!/usr/bin/env bash
# Host package provisioning. Existing installations are not converted.

setup_docker_packages=(docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin)
setup_docker_min_version=28.0

# Print the official APT URL, suite and architecture for this host.
setup_docker_platform() (
    local ID= VERSION_CODENAME= arch
    source /etc/os-release || return
    arch=$(dpkg --print-architecture) || return
    if [[ ! $ID =~ ^(debian|ubuntu)$ || ! $VERSION_CODENAME =~ ^[a-z][a-z0-9-]*$ ||
        ! $arch =~ ^(amd64|arm64)$ ]]; then
        setup_error 'automatic Docker installation requires Debian or Ubuntu on amd64 or arm64'
        return
    fi
    printf 'https://download.docker.com/linux/%s %s %s\n' "$ID" "$VERSION_CODENAME" "$arch"
)

# Refuse to replace an existing client, daemon or installed engine package.
# APT's no-removal option protects other conflicting host packages.
setup_docker_fresh_host() {
    if command -v docker >/dev/null || command -v dockerd >/dev/null ||
        setup_package_version docker.io >/dev/null || setup_package_version docker-ce >/dev/null ||
        [[ $(LC_ALL=C stat -Lc '%F' -- /var/run/docker.sock 2>/dev/null) == socket ||
        ${DOCKER_HOST+x} || ${DOCKER_CONTEXT+x} ]]; then
        setup_error 'found an existing Docker installation or connection; refusing to replace it'
        return
    fi
}

# PACKAGE URL SUITE ARCH. Only accept the candidate from the official stable
# source. Distinguish missing source metadata from an ambiguous/other origin.
setup_docker_policy() {
    local policy
    policy=$(LC_ALL=C apt-cache policy "$1") || return
    awk -v url="$2" -v suite="$3/stable" -v arch="$4" '
        $1 == "Candidate:" { candidate = $2 }
        $1 == "***" { version = $2; next }
        NF == 2 && $1 ~ /^[0-9]/ && $2 ~ /^-?[0-9]+$/ { version = $1; next }
        $1 ~ /^-?[0-9]+$/ && ($2 == url || $2 == url "/") && $3 == suite && $4 == arch && $NF == "Packages" {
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

# URL SUITE ARCH APPROVAL. Only the approved first-host plan skips the prompt.
# Never overwrite an administrator-configured source or key.
setup_docker_source() (
    local url=$1 suite=$2 arch=$3 approval=$4 stage policy
    local key=/etc/apt/keyrings/b9r-docker.asc source=/etc/apt/sources.list.d/b9r-docker.sources
    policy=$(LC_ALL=C apt-cache policy) || return
    if [[ $policy == *"$url"* || -e $source || -L $source || -e $key || -L $key ]]; then
        setup_error 'the Docker APT source or key already exists; review its configuration and APT priorities'
        return
    fi
    command -v curl >/dev/null || { setup_error 'install curl and ca-certificates before adding the Docker APT source'; return; }
    if [[ $approval != approved ]]; then
        setup_confirm "Add the official Docker APT source ($url $suite stable) and its signing key?" || return 1
    fi
    stage=$(mktemp -d) || return
    trap 'rm -rf -- "$stage"' EXIT
    curl -fsSL --retry 3 "$url/gpg" -o "$stage/key" || return
    printf 'Types: deb\nURIs: %s\nSuites: %s\nComponents: stable\nArchitectures: %s\nSigned-By: %s\n' \
        "$url" "$suite" "$arch" "$key" >"$stage/source" || return
    setup_as_root mkdir -p -- /etc/apt/keyrings &&
        setup_as_root bash -c '
            set -C
            umask 022
            cat "$1" >"$2" || exit
            if ! cat "$3" >"$4"; then rm -- "$2"; exit 1; fi
        ' b9r-docker-source "$stage/key" "$key" "$stage/source" "$source"
)

# Fresh installation only. Optional 'approved' and planned platform mean the
# first-host plan authorized the source/key and package set before metadata refresh.
# Candidate pins are transaction-local, not fixed release pins.
setup_install_docker() (
    source "$(dirname -- "${BASH_SOURCE[0]}")/engines/docker.sh"
    local approval=${1-} platform url suite arch package candidate pin
    local -a pins=()
    setup_docker_fresh_host || return
    platform=$(setup_docker_platform) || return
    if [[ $approval == approved && $platform != "${2-}" ]]; then
        setup_error 'the Docker APT source no longer matches the approved plan; rerun setup'
        return
    fi
    read -r url suite arch <<<"$platform"
    setup_require_apt || return
    setup_as_root apt-get -o APT::Update::Error-Mode=any update || return
    candidate=$(setup_docker_policy docker-ce "$url" "$suite" "$arch") || return
    if [[ $candidate == missing ]]; then
        setup_docker_source "$url" "$suite" "$arch" "$approval" || return
        setup_as_root apt-get -o APT::Update::Error-Mode=any update || return
    fi
    for package in "${setup_docker_packages[@]}"; do
        candidate=$(setup_docker_policy "$package" "$url" "$suite" "$arch") || return
        if [[ ! $candidate =~ ^[0-9][a-zA-Z0-9:~.+-]*$ ]]; then
            setup_error "no unambiguous official Docker APT candidate for $package; review APT priorities"
            return
        fi
        case "$package" in
            docker-ce|docker-ce-cli)
                dpkg --compare-versions "${candidate#*:}" ge "$setup_docker_min_version" ||
                    { setup_error "$package requires Docker $setup_docker_min_version or newer"; return; } ;;
            docker-compose-plugin)
                dpkg --compare-versions "${candidate#*:}" ge "$engine_compose_min_version" ||
                    { setup_error "Docker Compose $engine_compose_min_version or newer is required"; return; } ;;
        esac
        pins+=("$package=$candidate")
    done
    apt-get --simulate --no-remove install -- "${pins[@]}" >/dev/null ||
        { setup_error 'APT cannot install the official Docker package set without removals'; return; }
    if [[ $approval == approved ]]; then
        printf 'Installing official Docker packages: %s\n' "${pins[*]}"
    elif ! setup_confirm "Install official Docker packages: ${pins[*]}? Package scripts may start or restart services." Y; then
        setup_error 'Docker installation declined'
        return
    fi
    setup_docker_fresh_host || return
    for pin in "${pins[@]}"; do
        if [[ $(setup_docker_policy "${pin%%=*}" "$url" "$suite" "$arch") != "${pin#*=}" ]]; then
            setup_error 'the official Docker APT candidate changed after approval; rerun setup'
            return
        fi
    done
    setup_apt_install "${pins[@]}" || return
    setup_buildx_available || { setup_error 'Docker Buildx is still unavailable; check the Docker CLI plugin configuration'; return; }
    engine_require_compose
)
