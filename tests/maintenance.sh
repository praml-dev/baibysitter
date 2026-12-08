#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
scratch=$(mktemp -d)
cleanup() {
    local status=$?
    if (( status != 0 )); then
        for log in "$scratch"/{declined,accepted,podman,docker,gvisor,blocked,checksum,calls}; do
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
export REAL_GIT
REAL_GIT=$(command -v git)
export HOME="$scratch/home"
export SHELL=/bin/bash
mkdir "$HOME"

for name in apt-get apt-cache sudo dpkg-query docker dockerd podman sysbox-runc curl newuidmap newgidmap getsubids; do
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
        printf 'apt %s\n' "$*" >>"$CALLS" ;;
    apt-cache)
        case "$2" in
            docker.io|podman|runsc) printf '  Candidate: 2.0\n' ;;
        esac ;;
    dpkg-query)
        case "${*: -1}" in
            "${MOCK_INSTALLED_PACKAGE:-sysbox-ce}") printf 'installed 0.1\n' ;;
            *) exit 1 ;;
        esac ;;
    docker)
        case "$*" in
            '--host unix:///var/run/docker.sock ps --all --quiet') printf '%s\n' "${MOCK_CONTAINERS-}" ;;
            info*) printf 'server\nrunc\n' ;;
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

# Model a fresh host without removing Git from the runner.
export BASH_ENV="$scratch/bash-env"
cat >"$BASH_ENV" <<'STUB'
command() {
    if [[ $* == '-v sysbox-runc' && ${MOCK_INSTALLED_PACKAGE-} == none ]]; then
        return 1
    fi
    if [[ $* == '-v git' ]] && ! grep -Fxq 'apt --no-remove -o Dpkg::Options::=--force-confold install -y -- git' "$CALLS" 2>/dev/null; then
        return 1
    fi
    builtin command "$@"
}
STUB
cat >"$scratch/bin/git" <<'STUB'
#!/usr/bin/env bash
if [[ $1 == check-ref-format ]]; then
    grep -Fxq 'apt --no-remove -o Dpkg::Options::=--force-confold install -y -- git' "$CALLS" || exit 99
fi
exec "$REAL_GIT" "$@"
STUB
chmod +x "$scratch/bin/git"
upstream="$scratch/upstream"
"$REAL_GIT" init -q --initial-branch=main "$upstream"
cp -a "$root/b9r" "$root/lib" "$root/images" "$root/modules" "$upstream/"
"$REAL_GIT" -C "$upstream" add .
"$REAL_GIT" -C "$upstream" -c user.name=CI -c user.email=ci@example.invalid commit -qm fixture
"$REAL_GIT" config --global "url.file://$upstream.insteadOf" https://github.com/praml-dev/baibysitter.git

if printf 'n\n' | script -qefc 'bash -s -- --branch main <"$INSTALLER"' /dev/null >"$scratch/declined"; then
    printf 'Bootstrap continued after Git installation was declined.\n' >&2
    exit 1
fi
test ! -e "$CALLS"
# On approval, Git is installed before the first Git operation. The fake Docker
# client prevents verification, which leaves the checkout available for retry.
printf '\ndocker\nskip\n' | script -qefc 'bash -s -- --branch main <"$INSTALLER"' /dev/null >"$scratch/accepted" || :
grep -Fxq 'apt --no-remove -o Dpkg::Options::=--force-confold install -y -- git' "$CALLS"
test -x "$HOME/.local/bin/b9r"
grep -Fq 'Install it with APT? [Y/n]' "$scratch/accepted"
grep -q 'Engine to install or update' "$scratch/accepted"
grep -q 'Runtime to install or update' "$scratch/accepted"
grep -q 'workspace smoke test failed' "$scratch/accepted"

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
printf 'y\n' | MOCK_INSTALLED_PACKAGE=runsc script -qefc '"$CLI" setup --component gvisor' /dev/null >"$scratch/gvisor"
grep -Fxq 'apt --no-remove -o Dpkg::Options::=--force-confold install -y -- runsc=2.0' "$CALLS"

: >"$CALLS"
if printf 'y\n' | MOCK_CONTAINERS=existing script -qefc '"$CLI" setup --component sysbox' /dev/null >"$scratch/blocked"; then
    printf 'Sysbox maintenance proceeded with an existing Docker container.\n' >&2
    exit 1
fi
grep -q 'local Docker daemon has containers' "$scratch/blocked"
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

: >"$CALLS"
# Stop after the runtime prompt. The selected engine transaction must already have happened.
printf 'podman\ny\ninvalid\n' |
    MOCK_INSTALLED_PACKAGE=podman script -qefc '"$HOME/.local/bin/b9r" setup' /dev/null >"$scratch/podman" || :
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
    command() {
        if [[ $* == '-v newuidmap' ]] && ! grep -Fxq 'apt --no-remove -o Dpkg::Options::=--force-confold install -y -- uidmap' "$CALLS"; then
            return 1
        fi
        builtin command "$@"
    }
    exec {prompt_fd}<<<''
    setup_podman_access
)
grep -Fxq 'apt --no-remove -o Dpkg::Options::=--force-confold install -y -- uidmap' "$CALLS"

# A known broken Debian candidate must not win merely because it exists.
(
    source "$root/lib/host-setup.sh"
    setup_package_version() { printf '%s\n' '0.0~20240729.0-4+b7'; }
    setup_gvisor_source() {
        setup_confirm 'Add the official gVisor APT source and its signing key?' || return
        touch "$scratch/gvisor-source"
    }
    setup_candidate() {
        if [[ -f $scratch/gvisor-source && ${MOCK_APT_PINNED-} != 1 ]]; then
            printf '%s\n' '20261130.0'
        else
            printf '%s\n' '0.0~20240729.0-4+b7'
        fi
    }

    : >"$CALLS"
    exec {prompt_fd}<<<n
    if setup_maintain gvisor explicit >"$scratch/gvisor"; then exit 1; fi
    grep -Fq 'Debian #1102747' "$scratch/gvisor"
    test ! -e "$scratch/gvisor-source"
    grep -Fxq 'apt update' "$CALLS"
    test "$(wc -l <"$CALLS")" -eq 1

    : >"$CALLS"
    exec {prompt_fd}<<<$'y\ny'
    setup_maintain gvisor explicit >"$scratch/gvisor"
    grep -Fxq 'apt --no-remove -o Dpkg::Options::=--force-confold install -y -- runsc=20261130.0' "$CALLS"
    test "$(wc -l <"$CALLS")" -eq 3

    : >"$CALLS"
    exec {prompt_fd}<<<y
    if MOCK_APT_PINNED=1 setup_maintain gvisor explicit >"$scratch/gvisor" 2>&1; then exit 1; fi
    grep -Fq 'APT has no newer runsc candidate' "$scratch/gvisor"
    test "$(wc -l <"$CALLS")" -eq 2
)
