#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
scratch=$(mktemp -d)
# No arguments. EXIT trap: prints fixture logs on failure and removes $scratch.
cleanup() {
    local status=$?
    if (( status != 0 )); then
        for log in "$scratch"/{declined,accepted,podman,docker,gvisor,registration,checksum,calls}; do
            if [[ -f $log ]]; then printf '\n%s\n' "${log##*/}"; cat "$log"; fi
        done
    fi
    rm -rf -- "$scratch"
}
trap cleanup EXIT
trap 'printf "Maintenance test failed on line %s\n" "$LINENO" >&2' ERR
mkdir "$scratch/bin"
export PATH="$scratch/bin:$PATH"
export CALLS="$scratch/calls"
export CLI="$root/b9r"
export INSTALLER="$root/install.sh"
export REAL_GIT REAL_GREP
REAL_GIT=$(command -v git)
REAL_GREP=$(command -v grep)
export HOME="$scratch/home"
export SHELL=/bin/bash
export GIT_ALLOW_PROTOCOL=file
unset B9R_ENGINE B9R_RUNTIME DOCKER_HOST DOCKER_CONTEXT
mkdir "$HOME"

for name in apt-get apt-cache sudo dpkg-query docker dockerd podman sysbox-runc runsc systemctl curl grep newuidmap newgidmap getsubids; do
    cat >"$scratch/bin/$name" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
case "${0##*/}" in
    sudo) [[ $1 == -- ]] && shift; exec "$@" ;;
    apt-get)
        if [[ $* == *' install '* ]]; then
            [[ ${DEBIAN_FRONTEND-} == noninteractive && ${NEEDRESTART_MODE-} == l ]] || {
                printf 'APT install could open a dialog or restart services through needrestart.\n' >&2
                exit 99
            }
        fi
        printf 'apt %s\n' "$*" >>"$CALLS"
        if [[ $* == *' install '* && ( $* == *' docker-buildx='* || $* == *' docker-buildx-plugin='* ) &&
            ${MOCK_BUILDX_BROKEN-} != yes ]]; then touch "$CALLS.buildx"; fi ;;
    apt-cache)
        case "$2" in
            docker.io|docker-ce|podman) printf '  Candidate: 2.0\n' ;;
            docker-buildx|docker-buildx-plugin)
                if [[ ${MOCK_BUILDX_NO_CANDIDATE-} == yes ]]; then printf '  Candidate: (none)\n'; else printf '  Candidate: 0.30.1\n'; fi ;;
            runsc)
                printf '%s\n' 'runsc:' '  Installed: 0.1' '  Candidate: 2.0' '  Version table:' \
                    '     2.0 500' '        500 https://storage.googleapis.com/gvisor/releases release/main amd64 Packages' ;;
        esac ;;
    grep)
        # Exercise existing per-component menus independently of the distro.
        if [[ $* == '-Eq ^ID=(debian|ubuntu)$ /etc/os-release' ]]; then exit 1; fi
        exec "$REAL_GREP" "$@" ;;
    dpkg-query)
        case "${*: -1}" in
            "${MOCK_INSTALLED_PACKAGE:-sysbox-ce}") printf 'installed %s\n' "${MOCK_INSTALLED_VERSION:-0.1}" ;;
            *) exit 1 ;;
        esac ;;
    docker)
        case "$*" in
            *'ps --all --quiet')
                printf 'docker %s\n' "$*" >>"$CALLS"
                printf '%s' "${MOCK_CONTAINERS-}" ;;
            'info --format {{.ID}}') printf 'fixture-daemon\n' ;;
            '--host unix:///var/run/docker.sock info --format {{.ID}}')
                printf '%s\n' "${MOCK_LOCAL_DAEMON:-fixture-daemon}" ;;
            info*) printf 'server\nrunc\n' ;;
            --version) printf 'fixture Docker\n' ;;
            'buildx version')
                [[ ${MOCK_BUILDX_MISSING-} != yes || -f $CALLS.buildx ]] || exit 1
                printf 'fixture Buildx\n' ;;
            *) printf 'unexpected docker %s\n' "$*" >>"$CALLS"; exit 99 ;;
        esac ;;
    runsc)
        if [[ $* == --version ]]; then printf 'fixture runsc\n'; exit 0; fi
        printf 'runsc %s\n' "$*" >>"$CALLS"
        [[ $* == 'install --clobber=false' ]]
        if [[ ${MOCK_REGISTRATION_FAILURE-} == yes ]]; then exit 42; fi ;;
    systemctl)
        case "$*" in
            'is-active --quiet docker') ;;
            'reload docker') printf 'systemctl %s\n' "$*" >>"$CALLS" ;;
            *) exit 99 ;;
        esac ;;
    podman) [[ $1 == info ]] ;;
    newuidmap|newgidmap|getsubids) printf '0: fixture 100000 65536\n' ;;
    curl)
        printf 'curl %s\n' "$*" >>"$CALLS"
        printf 'bad download\n' >"${*: -1}" ;;
    sysbox-runc|dockerd) exit 99 ;;
esac
STUB
    chmod +x "$scratch/bin/$name"
done

# Simulate a runtime outside managed packages for the maintenance case below.
export BASH_ENV="$scratch/bash-env"
cat >"$BASH_ENV" <<'STUB'
command() {
    if [[ $* == '-v sysbox-runc' && ${MOCK_INSTALLED_PACKAGE-} == none ]]; then return 1; fi
    builtin command "$@"
}
STUB
upstream="$scratch/upstream"
"$REAL_GIT" init -q --initial-branch=main "$upstream"
cp -a "$root/b9r" "$root/lib" "$root/images" "$root/modules" "$upstream/"
"$REAL_GIT" -C "$upstream" add .
"$REAL_GIT" -C "$upstream" -c user.name=CI -c user.email=ci@example.invalid commit -qm fixture
"$REAL_GIT" config --global "url.file://$upstream.insteadOf" https://github.com/praml-dev/baibysitter.git

# Bootstrap downloads only; explicit setup remains a separate failing operation.
bash -s <"$INSTALLER" >"$scratch/accepted" 2>&1
test ! -e "$CALLS"
test ! -e "$HOME/.local/bin/b9r"
if printf 'docker\nskip\n' | script -qefc '"$HOME/.baibysitter/b9r" setup' /dev/null >"$scratch/accepted"; then exit 1; fi
grep -q 'Engine to install or update' "$scratch/accepted"
grep -q 'Runtime to install or update' "$scratch/accepted"
grep -q 'workspace smoke test failed' "$scratch/accepted"
test ! -e "$HOME/.local/bin/b9r"

: >"$CALLS"
printf '\n' | MOCK_INSTALLED_PACKAGE=podman script -qefc '"$CLI" setup --component podman' /dev/null >"$scratch/declined"
grep -Fq 'Update podman 2.0?' "$scratch/declined"
grep -Fq '[y/N]' "$scratch/declined"
grep -Fxq 'apt update' "$CALLS"
test "$(wc -l <"$CALLS")" -eq 1
printf 'y\n' | MOCK_INSTALLED_PACKAGE=podman script -qefc '"$CLI" setup --component podman' /dev/null >"$scratch/podman"
grep -Fxq 'apt --no-remove -o Dpkg::Options::=--force-confold install -y -- podman=2.0' "$CALLS"
printf 'y\n' | MOCK_INSTALLED_PACKAGE=docker.io script -qefc '"$CLI" setup --component docker' /dev/null >"$scratch/docker"
grep -Fxq 'apt --no-remove -o Dpkg::Options::=--force-confold install -y -- docker.io=2.0' "$CALLS"
# Docker itself may already be current. Install only the matching Buildx
# package, after its own explicit approval.
for package in docker.io docker-ce; do
    if [[ $package == docker.io ]]; then plugin=docker-buildx; else plugin=docker-buildx-plugin; fi
    rm -f "$CALLS.buildx"
    : >"$CALLS"
    printf 'y\n' | env MOCK_INSTALLED_PACKAGE="$package" MOCK_INSTALLED_VERSION=2.0 MOCK_BUILDX_MISSING=yes \
        script -qefc '"$CLI" setup --component docker' /dev/null >"$scratch/docker"
    grep -Fq "Install $plugin 0.30.1" "$scratch/docker"
    diff -u <(printf '%s\n' 'apt update'         "apt --no-remove -o Dpkg::Options::=--force-confold install -y -- $plugin=0.30.1") "$CALLS"

    # Existing usable plugin is left alone.
    : >"$CALLS"
    env MOCK_INSTALLED_PACKAGE="$package" MOCK_INSTALLED_VERSION=2.0 MOCK_BUILDX_MISSING=yes \
        script -qefc '"$CLI" setup --component docker' /dev/null </dev/null >"$scratch/docker"
    diff -u <(printf 'apt update\n') "$CALLS"

    # No approval means no package operation.
    rm -f "$CALLS.buildx"
    : >"$CALLS"
    printf 'n\n' | env MOCK_INSTALLED_PACKAGE="$package" MOCK_INSTALLED_VERSION=2.0 MOCK_BUILDX_MISSING=yes \
        script -qefc '"$CLI" setup --component docker' /dev/null >"$scratch/docker"
    grep -Fq 'Skipped maintenance for Docker Buildx' "$scratch/docker"
    diff -u <(printf 'apt update\n') "$CALLS"
done
# An unavailable package cannot be treated as an installed plugin.
: >"$CALLS"
if env MOCK_INSTALLED_PACKAGE=docker.io MOCK_INSTALLED_VERSION=2.0 MOCK_BUILDX_MISSING=yes MOCK_BUILDX_NO_CANDIDATE=yes \
    script -qefc '"$CLI" setup --component docker' /dev/null </dev/null >"$scratch/docker"; then exit 1; fi
grep -Fq 'no APT candidate for docker-buildx' "$scratch/docker"
diff -u <(printf 'apt update\n') "$CALLS"
# A package that did not make Buildx usable is not a successful installation.
: >"$CALLS"
if printf 'y\n' | env MOCK_INSTALLED_PACKAGE=docker.io MOCK_INSTALLED_VERSION=2.0 MOCK_BUILDX_MISSING=yes MOCK_BUILDX_BROKEN=yes \
    script -qefc '"$CLI" setup --component docker' /dev/null >"$scratch/docker"; then exit 1; fi
grep -Fq 'Docker Buildx is still unavailable' "$scratch/docker"

# A runtime update on a non-empty daemon needs approval but no container operations.
export MOCK_CONTAINERS=$'running-workload\nstopped-workload\n'
: >"$CALLS"
printf 'y\n' | MOCK_INSTALLED_PACKAGE=runsc script -qefc '"$CLI" setup --component gvisor' /dev/null >"$scratch/gvisor"
grep -Fq 'may restart services and interrupt running workloads' "$scratch/gvisor"
diff -u <(printf '%s\n' 'apt update' \
    'apt --no-remove -o Dpkg::Options::=--force-confold install -y -- runsc=2.0') "$CALLS"

: >"$CALLS"
printf 'n\n' | script -qefc '"$CLI" setup --component sysbox' /dev/null >"$scratch/declined"
grep -Fq 'Skipped maintenance for sysbox.' "$scratch/declined"
test ! -s "$CALLS"

if printf '\n' | MOCK_INSTALLED_PACKAGE=none script -qefc '"$CLI" setup --component sysbox' /dev/null >"$scratch/checksum"; then
    printf 'A corrupt Sysbox package passed its checksum.\n' >&2
    exit 1
fi
grep -Fq 'Install sysbox-ce' "$scratch/checksum"
grep -Fq '[Y/n]' "$scratch/checksum"
grep -q 'FAILED' "$scratch/checksum"
grep -q '^curl .*sysbox-ce_' "$CALLS"
test "$(wc -l <"$CALLS")" -eq 2
unset BASH_ENV

# The official release origin must win even when Debian or Ubuntu already
# offers runsc. These mocks never write real APT configuration.
(
    source "$root/lib/host-setup.sh"
    setup_package_version() { printf '%s\n' "${MOCK_DISTRO_VERSION}"; }
    apt-cache() {
        [[ $* == 'policy runsc' ]] || return 99
        local chosen=$MOCK_DISTRO_VERSION official=false
        if [[ -f $scratch/gvisor-source ]]; then
            official=true
            if [[ ${MOCK_PINNED-} != yes ]]; then chosen=20261226.0; fi
        fi
        printf '%s\n' 'runsc:' "  Installed: $MOCK_DISTRO_VERSION" "  Candidate: $chosen" '  Version table:'
        if [[ $official == true ]]; then
            printf '%s\n' '     20261226.0 500' '        500 https://storage.googleapis.com/gvisor/releases release/main amd64 Packages'
            if [[ ${MOCK_AMBIGUOUS-} == yes ]]; then
                printf '%s\n' '        500 https://mirror.example.invalid/stable main amd64 Packages'
            fi
        fi
        printf '%s\n' " *** $MOCK_DISTRO_VERSION 990" '        990 http://mirror.example.invalid/ stable/main amd64 Packages' '        100 /var/lib/dpkg/status'
    }
    setup_gvisor_source() {
        setup_confirm 'Add the official gVisor APT source and its signing key?' || return
        touch "$scratch/gvisor-source"
    }
    for MOCK_DISTRO_VERSION in 0.0~20240729.0-4+b7 0.0~20230807.0-4ubuntu0.24.04.3; do
        rm -f "$scratch/gvisor-source"
        : >"$CALLS"
        exec {prompt_fd}<> <(printf 'n\n')
        if setup_maintain gvisor explicit >"$scratch/gvisor"; then exit 1; fi
        test ! -e "$scratch/gvisor-source"
        diff -u <(printf 'apt update\n') "$CALLS"

        : >"$CALLS"
        exec {prompt_fd}<> <(printf 'y\ny\n')
        setup_maintain gvisor explicit >"$scratch/gvisor"
        test -f "$scratch/gvisor-source"
        diff -u <(printf '%s\n' 'apt update' 'apt update' \
            'apt --no-remove -o Dpkg::Options::=--force-confold install -y -- runsc=20261226.0') "$CALLS"

        # Reuse an existing official source, without asking to add it again.
        : >"$CALLS"
        exec {prompt_fd}<> <(printf 'n\n')
        if setup_maintain gvisor explicit >"$scratch/gvisor"; then exit 1; fi
        grep -Fq 'Skipped maintenance for gvisor' "$scratch/gvisor"
        diff -u <(printf 'apt update\n') "$CALLS"

        # Do not bypass administrator pins or choose an ambiguous origin.
        for mode in MOCK_PINNED MOCK_AMBIGUOUS; do
            : >"$CALLS"
            exec {prompt_fd}<> <(printf 'y\n')
            export "$mode=yes"
            if setup_maintain gvisor explicit >"$scratch/gvisor" 2>&1; then exit 1; fi
            unset "$mode"
            grep -Fq 'APT does not select a runsc candidate from the official gVisor release source' "$scratch/gvisor"
            diff -u <(printf 'apt update\n') "$CALLS"
        done
    done

    # A source change while the version prompt is open cannot change the approved origin.
    setup_confirm() { MOCK_PINNED=yes; return 0; }
    : >"$CALLS"
    if setup_maintain gvisor explicit >"$scratch/gvisor" 2>&1; then exit 1; fi
    grep -Fq 'official gVisor APT candidate changed after approval' "$scratch/gvisor"
    diff -u <(printf 'apt update\n') "$CALLS"
)

# Registration still requires the same local daemon and its own approval.
(
    source "$root/lib/host-setup.sh"
    setup_docker_group=false
    : >"$CALLS"
    exec {prompt_fd}<> <(printf 'y\n')
    if MOCK_LOCAL_DAEMON=other-daemon setup_register_gvisor >"$scratch/registration" 2>&1; then exit 1; fi
    grep -Fq 'register runsc on the selected Docker host' "$scratch/registration"
    test ! -s "$CALLS"

    exec {prompt_fd}<> <(printf 'n\n')
    setup_register_gvisor
    test ! -s "$CALLS"

    exec {prompt_fd}<> <(printf 'y\n')
    setup_register_gvisor
    diff -u <(printf '%s\n' 'runsc install --clobber=false' 'systemctl reload docker') "$CALLS"

    : >"$CALLS"
    exec {prompt_fd}<> <(printf 'y\n')
    status=0
    MOCK_REGISTRATION_FAILURE=yes setup_register_gvisor || status=$?
    test "$status" = 42
    diff -u <(printf '%s\n' 'runsc install --clobber=false') "$CALLS"
)
unset MOCK_CONTAINERS

: >"$CALLS"
# Stop after the runtime prompt. The selected engine transaction must already have happened.
printf 'podman\ny\ninvalid\n' |
    MOCK_INSTALLED_PACKAGE=podman script -qefc '"$HOME/.baibysitter/b9r" setup' /dev/null >"$scratch/podman" || :
grep -Fq 'Engine to install or update [docker/podman/skip] (default docker)' "$scratch/podman"
grep -Fq 'Runtime to install or update [builtin/skip] (default builtin)' "$scratch/podman"
grep -Fxq 'apt --no-remove -o Dpkg::Options::=--force-confold install -y -- podman=2.0' "$CALLS"
test "$(wc -l <"$CALLS")" -eq 2
test ! -e "$HOME/.baibysitter/config.sh"

# Missing Podman helpers are repaired through the same approved APT path.
: >"$CALLS"
(
    unset CONTAINER_HOST CONTAINER_CONNECTION
    source "$root/lib/host-setup.sh"
    # Args: Bash command builtin arguments. Makes -v newuidmap fail until the
    # mock APT call installs uidmap; delegates other calls to the builtin.
    command() {
        if [[ $* == '-v newuidmap' ]] && ! grep -Fxq 'apt --no-remove -o Dpkg::Options::=--force-confold install -y -- uidmap' "$CALLS"; then
            return 1
        fi
        builtin command "$@"
    }
    exec {prompt_fd}<> <(printf '\n')
    setup_podman_access
)
grep -Fxq 'apt --no-remove -o Dpkg::Options::=--force-confold install -y -- uidmap' "$CALLS"
