#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
source "$root/lib/defaults.sh"
export SYSBOX_RELEASE=$B9R_DEFAULT_SYSBOX_RELEASE
export SYSBOX_DOWNLOAD_BASE=$B9R_DEFAULT_SYSBOX_DOWNLOAD_BASE
export SYSBOX_AMD64_SHA256=$B9R_DEFAULT_SYSBOX_AMD64_SHA256
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
trap 'printf "Setup-plan fixture failed on line %s\n" "$LINENO" >&2; if [[ -f $scratch/output ]]; then tail -n 40 "$scratch/output" >&2; fi' ERR
export HOME="$scratch/home" SHELL=/bin/bash STATE="$scratch/state"
export CLI="$HOME/.baibysitter/b9r"
export scratch
export CALLS="$scratch/calls" REAL_GREP REAL_STAT REAL_DPKG REAL_ID FIXTURE_USER
REAL_GREP=$(command -v grep)
REAL_STAT=$(command -v stat)
REAL_DPKG=$(command -v dpkg)
REAL_ID=$(command -v id)
FIXTURE_USER=$(id -un)
mkdir "$HOME" "$STATE" "$scratch/bin"
export PATH="$scratch/bin:$PATH" GIT_ALLOW_PROTOCOL=file
unset B9R_ENGINE B9R_RUNTIME DOCKER_HOST DOCKER_CONTEXT CONTAINER_HOST CONTAINER_CONNECTION

# Hide real host tools until the simulated package transaction makes them available.
export BASH_ENV="$scratch/bash-env"
cat >"$BASH_ENV" <<'STUB'
# Args: command builtin arguments. Simulates package presence for selected -v probes.
command() {
    if [[ $# == 2 && $1 == -v ]]; then
        case "$2" in
            docker|dockerd) [[ -f $STATE/docker ]]; return ;;
            sysbox-runc) [[ -f $STATE/sysbox ]]; return ;;
            runsc) [[ -f $STATE/runsc ]]; return ;;
            podman) [[ -f $STATE/podman ]]; return ;;
            newuidmap|newgidmap) [[ -f $STATE/uidmap ]]; return ;;
        esac
    fi
    builtin command "$@"
}
STUB

cat >"$scratch/bin/fixture" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
case "${0##*/}" in
    grep)
        if [[ $* == '-Eq ^ID=(debian|ubuntu)$ /etc/os-release' ]]; then
            exec "$REAL_GREP" -Eq "$2" <<<"ID=${MOCK_DISTRO:-debian}"
        fi
        exec "$REAL_GREP" "$@" ;;
    stat)
        if [[ $* == '-Lc %F -- /var/run/docker.sock' ]]; then
            [[ ${MOCK_SOCKET-} == active ]] && printf 'socket\n'
        elif [[ $* == '-Lc %F %u %G %g %A -- /var/run/docker.sock' ]]; then
            [[ -f $STATE/docker ]]
            printf 'socket 0 docker 987 srw-rw----\n'
        else
            exec "$REAL_STAT" "$@"
        fi ;;
    dpkg-query)
        if [[ ${*: -1} == runsc && -f $STATE/runsc-package ]]; then
            printf 'installed %s\n' "$(cat "$STATE/runsc-package")"
        elif [[ -n ${MOCK_DOCKER_PACKAGE-} && ${*: -1} == "$MOCK_DOCKER_PACKAGE" ]] ||
            [[ ${*: -1} == docker.io && -f $STATE/docker-package ]]; then
            printf 'installed 26.1.5+dfsg1-9\n'
        else exit 1; fi ;;
    dpkg)
        if [[ $* == --print-architecture ]]; then
            printf '%s\n' "${MOCK_ARCH:-amd64}"
        else
            exec "$REAL_DPKG" "$@"
        fi ;;
    id)
        case "$*" in
            -G) printf '1000\n' ;;
            "-G $FIXTURE_USER")
                if [[ -f $STATE/group ]]; then printf '1000 987\n'; else printf '1000\n'; fi ;;
            *) exec "$REAL_ID" "$@" ;;
        esac ;;
    apt-cache)
        [[ $1 == policy ]]
        if [[ ${MOCK_UNAVAILABLE-} == "$2" ]]; then printf '  Candidate: (none)\n'; exit 0; fi
        case "$2" in
            docker.io) printf '  Candidate: 26.1.5+dfsg1-9\n' ;;
            docker-buildx) printf '  Candidate: 0.13.1+ds1-3\n' ;;
            docker-buildx-plugin) printf '  Candidate: 0.30.1-1\n' ;;
            podman) printf '  Candidate: 5.4.2+ds1-2\n' ;;
            uidmap) printf '  Candidate: 1:4.17.4-2\n' ;;
            runsc)
                printf '%s\n' 'runsc:' '  Candidate: 20261226.0' '  Version table:' \
                    '     20261226.0 500' '        500 https://storage.googleapis.com/gvisor/releases release/main amd64 Packages' ;;
            *) exit 99 ;;
        esac ;;
    sudo)
        [[ $1 == -- ]]
        shift
        printf 'sudo %s\n' "$*" >>"$CALLS"
        exec "$@" ;;
    apt-get)
        if [[ $* == update ]]; then exit 0; fi
        if [[ $* == '--simulate --no-remove install -- '* ]]; then
            [[ ${MOCK_UNSOLVABLE-} != yes ]]
            case "$*" in
                *' docker.io=26.1.5+dfsg1-9 docker-buildx=0.13.1+ds1-3'|\
                '--simulate --no-remove install -- docker-buildx=0.13.1+ds1-3'|\
                '--simulate --no-remove install -- docker-buildx-plugin=0.30.1-1'|*' podman=5.4.2+ds1-2'|\
                *' podman=5.4.2+ds1-2 uidmap=1:4.17.4-2'|'--simulate --no-remove install -- uidmap=1:4.17.4-2') ;;
                *) exit 99 ;;
            esac
            exit
        fi
        [[ ${DEBIAN_FRONTEND-} == noninteractive && ${NEEDRESTART_MODE-} == l ]]
        case "$*" in
            '--no-remove -o Dpkg::Options::=--force-confold install -y -- docker.io=26.1.5+dfsg1-9 docker-buildx=0.13.1+ds1-3')
                touch "$STATE/docker" "$STATE/docker-package" "$STATE/buildx" ;;
            '--no-remove -o Dpkg::Options::=--force-confold install -y -- docker-buildx=0.13.1+ds1-3'|\
            '--no-remove -o Dpkg::Options::=--force-confold install -y -- docker-buildx-plugin=0.30.1-1')
                [[ -f $STATE/docker ]]
                touch "$STATE/buildx" ;;
            '--no-remove -o Dpkg::Options::=--force-confold install -y -- podman=5.4.2+ds1-2 uidmap=1:4.17.4-2')
                touch "$STATE/podman" "$STATE/uidmap" ;;
            '--no-remove -o Dpkg::Options::=--force-confold install -y -- runsc=20261226.0')
                [[ -f $STATE/docker ]]
                touch "$STATE/runsc"
                printf '20261226.0\n' >"$STATE/runsc-package" ;;
            '--no-remove -o Dpkg::Options::=--force-confold install -y -- uidmap=1:4.17.4-2')
                [[ -f $STATE/podman ]]
                touch "$STATE/uidmap" ;;
            '--no-remove -o Dpkg::Options::=--force-confold install -y -- '/tmp/b9r-sysbox.*/sysbox-ce_${SYSBOX_RELEASE}.linux_amd64.deb)
                [[ -f $STATE/docker && -f $STATE/checksum ]]
                if [[ ${MOCK_VENDOR_FAILURE-} == yes ]]; then
                    [[ -s $STATE/containers ]]
                    printf 'Sysbox vendor package refused installation\n' >&2
                    exit 100
                fi
                touch "$STATE/sysbox" ;;
            *) exit 99 ;;
        esac ;;
    curl)
        [[ $* == *"$SYSBOX_DOWNLOAD_BASE/v$SYSBOX_RELEASE/sysbox-ce_${SYSBOX_RELEASE}.linux_amd64.deb -o "* ]]
        printf 'download sysbox\n' >>"$CALLS"
        printf 'fixture package\n' >"${*: -1}" ;;
    sha256sum)
        [[ $* == --check ]]
        IFS=' ' read -r digest file
        [[ $digest == "$SYSBOX_AMD64_SHA256" ]]
        [[ $file == "sysbox-ce_${SYSBOX_RELEASE}.linux_amd64.deb" && -s $file && ${MOCK_BAD_CHECKSUM-} != yes ]]
        touch "$STATE/checksum" ;;
    docker)
        [[ -f $STATE/docker ]]
        case "$*" in
            'context show') printf '%s\n' "${MOCK_CONTEXT:-default}" ;;
            'buildx version')
                [[ -f $STATE/buildx || ( -f $STATE/existing && ${MOCK_BUILDX_MISSING-} != yes ) ]] || exit 1
                printf 'fixture buildx\n' ;;
            *'ps --all --quiet')
                printf 'docker %s\n' "$*" >>"$CALLS"
                if [[ -f $STATE/containers ]]; then cat "$STATE/containers"; fi ;;
            'info --format {{if .ServerVersion}}{{println "server"}}{{range $name, $value := .Runtimes}}{{println $name}}{{end}}{{end}}')
                printf 'server\nrunc\n'
                if [[ -f $STATE/runsc ]]; then printf 'runsc\n'; fi ;;
            *'info --format '*)
                default=runc
                if [[ ${MOCK_CHANGE_DEFAULT-} == yes && $* != *'.Runtimes'* ]]; then default=sysbox-runc; fi
                if [[ ${MOCK_CHANGE_AFTER_VENDOR-} == yes && -f $STATE/sysbox ]]; then default=sysbox-runc; fi
                printf 'fixture-daemon %s' "$default"
                if [[ $* == *'.Runtimes'* ]]; then
                    printf ' runc'
                    if [[ -f $STATE/sysbox ]]; then printf ' sysbox-runc'; fi
                    if [[ -f $STATE/runsc ]]; then printf ' runsc'; fi
                fi
                printf '\n' ;;
            info)
                [[ ${FIXTURE_SG-} == active || -f $STATE/existing ]] ||
                    { printf 'Docker socket: permission denied\n' >&2; exit 1; } ;;
            *) printf 'unexpected docker %s\n' "$*" >>"$CALLS"; exit 99 ;;
        esac ;;
    podman)
        [[ -f $STATE/podman ]]
        case "$*" in
            'info --format {{.Host.Security.Rootless}} {{.Host.ServiceIsRemote}}')
                # Podman info may initialize local state, so it must run after approval.
                touch "$STATE/podman-info"
                printf '%s\n' "${MOCK_PODMAN_MODE:-true false}" ;;
            info) [[ -f $STATE/uidmap ]] ;;
            *) exit 99 ;;
        esac ;;
    getsubids)
        [[ $* == "$FIXTURE_USER" || $* == "-g $FIXTURE_USER" ]]
        [[ ${MOCK_SUBIDS-} != missing ]] && printf '0: %s 100000 65536\n' "$FIXTURE_USER" ;;
    usermod)
        [[ $* == "-aG docker -- $FIXTURE_USER" && -f $STATE/docker ]]
        touch "$STATE/group" ;;
    sg)
        [[ $1 == docker && $2 == -c && -f $STATE/group ]]
        export FIXTURE_SG=active
        exec /bin/sh -c "$3" ;;
    *) exit 99 ;;
esac
STUB
chmod +x "$scratch/bin/fixture"
for cmd in grep stat dpkg dpkg-query id apt-cache sudo apt-get curl sha256sum docker podman getsubids usermod sg; do
    ln -s fixture "$scratch/bin/$cmd"
done

# No arguments. Reset the isolated installed checkout and simulated host.
fresh_fixture() {
    rm -rf -- "$HOME/.baibysitter" "$HOME/.local" "$HOME/.bashrc" "$HOME/.zshrc" "$STATE"
    rm -f -- "$CALLS"
    mkdir "$STATE" "$HOME/.baibysitter"
    cp -a "$root/b9r" "$root/lib" "$root/modules" "$root/proxies" "$root/images" "$HOME/.baibysitter/"
    # Use production setup/config/host maintenance with a simulated workspace.
    cat >"$HOME/.baibysitter/lib/workspace.sh" <<'STUB'
#!/usr/bin/env bash
source "${BASH_SOURCE[0]%/*}/config.sh"
source "${BASH_SOURCE[0]%/*}/images.sh"
workspace_create() {
    [[ $2 == debian-13 && $3 == probe ]] || return 1
    [[ ${MOCK_FAIL_PROBE-} != yes ]] || return 1
    case "$B9R_ENGINE/$B9R_RUNTIME" in
        docker/*)
            [[ ${FIXTURE_SG-} == active || -f $STATE/existing ]] || return 1
            case "$B9R_RUNTIME" in
                sysbox) [[ -f $STATE/sysbox ]] ;;
                gvisor) [[ -f $STATE/runsc ]] ;;
                builtin) : ;;
                *) return 99 ;;
            esac ;;
        podman/builtin) [[ ${FIXTURE_SG-} != active && -f $STATE/podman && ! -f $STATE/docker ]] ;;
        *) return 99 ;;
    esac || return
    printf 'verify %s/%s\n' "$B9R_ENGINE" "$B9R_RUNTIME" >>"$CALLS"
}
STUB
    cat >"$HOME/.baibysitter/proxies/cliproxyapi/proxy.sh" <<'STUB'
#!/usr/bin/env bash
printf 'unexpected proxy invocation\n' >>"$CALLS"
touch "$STATE/proxy"
exit 99
STUB
}

# No arguments. A declined plan must leave the downloaded checkout alone.
unchanged() {
    test ! -e "$CALLS"
    test ! -e "$HOME/.local"
    test -x "$CLI"
    test ! -e "$HOME/.baibysitter/config.sh"
    test ! -e "$HOME/.bashrc"
    test ! -e "$HOME/.zshrc"
    test ! -e "$STATE/podman-info"
}
fresh_fixture

for answer in '' n; do
    if printf '%s\n' "$answer" | script -qefc '"$CLI" setup' /dev/null >"$scratch/output"; then exit 1; fi
    grep -Fq 'Baibysitter | Debian / Ubuntu install plan' "$scratch/output"
    grep -Fq 'root-level host access' "$scratch/output"
    grep -Fq 'Choice [1/2/y/N]' "$scratch/output"
    unchanged
done
if setsid -w "$CLI" setup >"$scratch/output" 2>&1; then exit 1; fi
grep -Fq 'No controlling terminal' "$scratch/output"
unchanged

if printf '\004' | script -qefc '"$CLI" setup' /dev/null >"$scratch/output"; then exit 1; fi
grep -Fq 'setup declined; nothing was installed' "$scratch/output"
unchanged

for conflict in MOCK_SOCKET=active MOCK_UNAVAILABLE=docker.io MOCK_UNAVAILABLE=docker-buildx MOCK_UNSOLVABLE=yes MOCK_ARCH=i386; do
    if printf 'y\nn\n' | env "$conflict" script -qefc '"$CLI" setup' /dev/null >"$scratch/output"; then exit 1; fi
    if grep -Fq 'y  Apply this plan' "$scratch/output"; then exit 1; fi
    unchanged
done

# Command conflicts fail before package operations.
mkdir -p "$HOME/.local/bin"
touch "$HOME/.local/bin/b9r"
if printf 'y\n' | script -qefc '"$CLI" setup' /dev/null >"$scratch/output"; then exit 1; fi
grep -Fq 'already exists. Move it before setting up' "$scratch/output"
rm -r -- "$HOME/.local"
unchanged

# One approval applies only the displayed pins, without refreshing APT metadata.
printf 'yes\n' | script -qefc '"$CLI" setup' /dev/null >"$scratch/output"
test "$(grep -cF 'y  Apply this plan' "$scratch/output")" = 1
if grep -Eq 'Engine to install|Runtime to install|Add .* local docker group\?' "$scratch/output"; then exit 1; fi
diff -u <(printf '%s\n' \
    'sudo env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l apt-get --no-remove -o Dpkg::Options::=--force-confold install -y -- docker.io=26.1.5+dfsg1-9 docker-buildx=0.13.1+ds1-3' \
    'sudo env -u DOCKER_HOST -u DOCKER_CONTEXT docker --host unix:///var/run/docker.sock info --format {{if .ServerVersion}}{{.ID}} {{.DefaultRuntime}}{{end}}' \
    'download sysbox' \
    "sudo env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l apt-get --no-remove -o Dpkg::Options::=--force-confold install -y -- /tmp/b9r-sysbox.FIXTURE/sysbox-ce_${SYSBOX_RELEASE}.linux_amd64.deb" \
    "sudo usermod -aG docker -- $FIXTURE_USER" \
    'verify docker/sysbox') <(awk '{ sub("/tmp/b9r-sysbox[.][^/]+/", "/tmp/b9r-sysbox.FIXTURE/"); print }' "$CALLS")
test "$(readlink "$HOME/.local/bin/b9r")" = "$HOME/.baibysitter/b9r"
grep -Fxq 'export B9R_RUNTIME="${B9R_RUNTIME-sysbox}"' "$HOME/.baibysitter/config.sh"
test ! -e "$STATE/proxy"
grep -qx '# baibysitter PATH' "$HOME/.bashrc"
grep -qx '# baibysitter active workspace' "$HOME/.bashrc"
grep -q 'Setup complete' "$scratch/output"
printf '\n' | B9R_ENGINE=docker B9R_RUNTIME=sysbox script -qefc '"$CLI" setup' /dev/null >"$scratch/output"
test "$(grep -c '^# baibysitter PATH$' "$HOME/.bashrc")" = 1
test "$(grep -c '^# baibysitter active workspace$' "$HOME/.bashrc")" = 1
test "$(readlink "$HOME/.local/bin/b9r")" = "$HOME/.baibysitter/b9r"
grep -Fq 'Setup complete' "$scratch/output"

# Cancel after changing the engine; even a recalculated valid plan cannot mutate the host.
fresh_fixture
if printf '1\n2\nn\n' | script -qefc '"$CLI" setup' /dev/null >"$scratch/output"; then exit 1; fi
test "$(grep -cF 'Baibysitter | Debian / Ubuntu install plan' "$scratch/output")" = 2
grep -Eq '^  1 Engine +podman$' <(tr -d '\r' <"$scratch/output")
grep -Eq '^  2 Runtime +builtin$' <(tr -d '\r' <"$scratch/output")
grep -Fq '    plus dependencies' "$scratch/output"
grep -Eq '^    podman=5.4.2[+]ds1-2$' <(tr -d '\r' <"$scratch/output")
grep -Eq '^    uidmap=1:4.17.4-2$' <(tr -d '\r' <"$scratch/output")
unchanged

# A complete backend plan states explicitly that no APT packages are needed.
fresh_fixture
touch "$STATE/docker" "$STATE/sysbox"
if printf 'n\n' | script -qefc '"$CLI" setup' /dev/null >"$scratch/output"; then exit 1; fi
grep -Fq 'APT packages: none' "$scratch/output"
unchanged

# A selected backend without its prerequisites cannot apply.
fresh_fixture
if printf '1\n2\ny\nn\n' | MOCK_SUBIDS=missing script -qefc '"$CLI" setup' /dev/null >"$scratch/output"; then exit 1; fi
grep -Fq 'needs subordinate UID and GID ranges' "$scratch/output"
test "$(grep -cF 'y  Apply this plan' "$scratch/output")" = 1
unchanged

# Podman may replace an unavailable Docker plan; only the final pins are installed.
printf '1\n2\n2\ny\n' | MOCK_UNAVAILABLE=docker.io script -qefc '"$CLI" setup' /dev/null >"$scratch/output"
grep -Fq 'No APT candidate for docker.io' "$scratch/output"
grep -Fq 'Podman supports only builtin.' "$scratch/output"
grep -Fxq 'sudo env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l apt-get --no-remove -o Dpkg::Options::=--force-confold install -y -- podman=5.4.2+ds1-2 uidmap=1:4.17.4-2' "$CALLS"
grep -Fxq 'verify podman/builtin' "$CALLS"
if grep -Eq 'docker|sysbox|usermod' "$CALLS"; then exit 1; fi

# An existing local rootless Podman backend needs only checkout and verification.
fresh_fixture
touch "$STATE/podman" "$STATE/uidmap"
if printf 'n\n' | B9R_ENGINE=podman script -qefc '"$CLI" setup' /dev/null >"$scratch/output"; then exit 1; fi
grep -Fq 'y  Apply this plan' "$scratch/output"
unchanged
printf 'y\n' | B9R_ENGINE=podman script -qefc '"$CLI" setup' /dev/null >"$scratch/output"
grep -Fq 'Reuse installed Podman after verifying it is local and rootless' "$scratch/output"
diff -u <(printf 'verify podman/builtin\n') "$CALLS"

# An explicit connection override must not get an install plan.
fresh_fixture
touch "$STATE/podman" "$STATE/uidmap"
if printf 'y\nn\n' | B9R_ENGINE=podman CONTAINER_CONNECTION=fixture \
    script -qefc '"$CLI" setup' /dev/null >"$scratch/output"; then exit 1; fi
grep -Fq 'without a connection override' "$scratch/output"
if grep -Fq 'y  Apply this plan' "$scratch/output"; then exit 1; fi
unchanged

# Reject a rootful or remote backend before installing even an approved helper.
for mode in 'false false' 'true true'; do
    fresh_fixture
    touch "$STATE/podman"
    if printf 'y\n' | B9R_ENGINE=podman MOCK_PODMAN_MODE="$mode" \
        script -qefc '"$CLI" setup' /dev/null >"$scratch/output"; then exit 1; fi
    grep -Fq 'did not select a working local rootless engine' "$scratch/output"
    test ! -e "$CALLS"
    test ! -f "$HOME/.baibysitter/config.sh"
done

# Missing helpers can be approved without reinstalling Podman.
fresh_fixture
touch "$STATE/podman"
printf 'y\n' | B9R_ENGINE=podman script -qefc '"$CLI" setup' /dev/null >"$scratch/output"
diff -u <(printf '%s\n' 'sudo env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l apt-get --no-remove -o Dpkg::Options::=--force-confold install -y -- uidmap=1:4.17.4-2' \
    'verify podman/builtin') "$CALLS"

# Switching just the runtime retains Docker, but never downloads or installs Sysbox.
fresh_fixture
printf '2\n2\ny\n' | script -qefc '"$CLI" setup' /dev/null >"$scratch/output"
grep -Fxq 'verify docker/builtin' "$CALLS"
if grep -Fq 'sysbox' "$CALLS"; then exit 1; fi

# No arguments. Model an accessible daemon with running and stopped workloads.
existing_docker() {
    touch "$STATE/docker" "$STATE/existing"
    printf '%s\n' running-workload stopped-workload >"$STATE/containers"
}

# Debian and Ubuntu hosts can reuse registered runtimes even with existing containers.
for scenario in debian/sysbox ubuntu/gvisor; do
    fresh_fixture
    distro=${scenario%/*} runtime=${scenario#*/}
    existing_docker
    if [[ $runtime == sysbox ]]; then touch "$STATE/sysbox"; else touch "$STATE/runsc"; fi
    printf 'y\n' | env MOCK_DISTRO="$distro" B9R_RUNTIME="$runtime" \
        script -qefc '"$CLI" setup' /dev/null >"$scratch/output"
    grep -Fq 'Reuse installed Docker without package changes' "$scratch/output"
    diff -u <(printf 'verify docker/%s\n' "$runtime") "$CALLS"
done

# Fresh Debian and Ubuntu Docker/gVisor plans may apply the official runsc
# candidate only after the plan and the separately displayed package approval.
for distro in debian ubuntu; do
    fresh_fixture
    if printf '2\n3\nn\n' | env MOCK_DISTRO="$distro" script -qefc '"$CLI" setup' /dev/null >"$scratch/output"; then exit 1; fi
    grep -Fq 'official signed APT release source (separate approvals)' "$scratch/output"
    unchanged

    printf '2\n3\ny\ny\n' | env MOCK_DISTRO="$distro" script -qefc '"$CLI" setup' /dev/null >"$scratch/output"
    grep -Fq 'Install runsc 20261226.0?' "$scratch/output"
    grep -Fxq 'sudo apt-get update' "$CALLS"
    grep -Fxq 'sudo env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l apt-get --no-remove -o Dpkg::Options::=--force-confold install -y -- runsc=20261226.0' "$CALLS"
    grep -Fxq 'verify docker/gvisor' "$CALLS"
    if grep -Fq sysbox "$CALLS"; then exit 1; fi
done

# An existing distribution-packaged runtime gets the same official-source
# maintenance plan, but no upgrade occurs without the separate approval.
fresh_fixture
existing_docker
touch "$STATE/runsc"
printf '0.0~20240729.0-4+b7\n' >"$STATE/runsc-package"
if printf 'y\nn\n' | B9R_RUNTIME=gvisor script -qefc '"$CLI" setup' /dev/null >"$scratch/output"; then exit 1; fi
grep -Fq 'Update runsc 20261226.0?' "$scratch/output"
diff -u <(printf 'sudo apt-get update\n') "$CALLS"
test ! -e "$HOME/.baibysitter/config.sh"

# Existing package-managed Docker: missing Buildx is shown as its own pin.
for package in docker.io docker-ce; do
    fresh_fixture
    existing_docker
    touch "$STATE/sysbox"
    if [[ $package == docker.io ]]; then plugin=docker-buildx=0.13.1+ds1-3; else plugin=docker-buildx-plugin=0.30.1-1; fi
    if printf 'n\n' | env MOCK_DOCKER_PACKAGE="$package" MOCK_BUILDX_MISSING=yes \
        script -qefc '"$CLI" setup' /dev/null >"$scratch/output"; then exit 1; fi
    grep -Fq "$plugin" "$scratch/output"
    unchanged
    printf 'y\n' | env MOCK_DOCKER_PACKAGE="$package" MOCK_BUILDX_MISSING=yes \
        script -qefc '"$CLI" setup' /dev/null >"$scratch/output"
    diff -u <(printf '%s\n' "sudo env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l apt-get --no-remove -o Dpkg::Options::=--force-confold install -y -- $plugin" 'verify docker/sysbox') "$CALLS"
done

# A non-empty daemon still gets an approvable plan and a restart warning.
fresh_fixture
existing_docker
if printf 'n\n' | script -qefc '"$CLI" setup' /dev/null >"$scratch/output"; then exit 1; fi
grep -Fq 'y  Apply this plan' "$scratch/output"
grep -Fq 'may restart Docker' "$scratch/output"
unchanged

# Approval adds only Sysbox; no container enumeration, mutation, or Docker upgrade.
printf 'y\n' | script -qefc '"$CLI" setup' /dev/null >"$scratch/output"
sysbox_install_call="sudo env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l apt-get --no-remove -o Dpkg::Options::=--force-confold install -y -- /tmp/b9r-sysbox.FIXTURE/sysbox-ce_${SYSBOX_RELEASE}.linux_amd64.deb"
diff -u <(printf '%s\n' 'download sysbox' "$sysbox_install_call" 'verify docker/sysbox') \
    <(awk '{ sub("/tmp/b9r-sysbox[.][^/]+/", "/tmp/b9r-sysbox.FIXTURE/"); print }' "$CALLS")

# A simulated vendor refusal propagates APT's failure status and stops setup.
fresh_fixture
existing_docker
status=0
printf 'y\n' | MOCK_VENDOR_FAILURE=yes script -qefc '"$CLI" setup' /dev/null >"$scratch/output" || status=$?
test "$status" = 100
grep -Fq 'Sysbox vendor package refused installation' "$scratch/output"
diff -u <(printf '%s\n' 'download sysbox' "$sysbox_install_call") \
    <(awk '{ sub("/tmp/b9r-sysbox[.][^/]+/", "/tmp/b9r-sysbox.FIXTURE/"); print }' "$CALLS")
test ! -e "$STATE/sysbox"
test ! -e "$STATE/proxy"
test ! -e "$HOME/.local"
test ! -e "$HOME/.baibysitter/config.sh"
if grep -Fq 'Setup complete' "$scratch/output"; then exit 1; fi

# Never keep applying the plan if the effective daemon default has changed.
fresh_fixture
touch "$STATE/docker" "$STATE/existing" "$STATE/sysbox"
if printf 'y\n' | MOCK_CHANGE_DEFAULT=yes script -qefc '"$CLI" setup' /dev/null >"$scratch/output"; then exit 1; fi
grep -Fq 'default runtime changed after approval' "$scratch/output"
test ! -e "$CALLS"
test ! -e "$HOME/.baibysitter/config.sh"

# A daemon default change during vendor maintenance also stops setup verification.
fresh_fixture
touch "$STATE/docker" "$STATE/existing"
if printf 'y\n' | MOCK_CHANGE_AFTER_VENDOR=yes script -qefc '"$CLI" setup' /dev/null >"$scratch/output"; then exit 1; fi
grep -Fq 'default runtime changed; setup verification was stopped' "$scratch/output"
if grep -Eq '^verify |usermod|docker (rm|prune)' "$CALLS"; then exit 1; fi
test ! -e "$HOME/.baibysitter/config.sh"

# A failed checksum stops before Sysbox installation and enrollment.
fresh_fixture
if printf 'y\n' | MOCK_BAD_CHECKSUM=yes script -qefc '"$CLI" setup' /dev/null >"$scratch/output"; then exit 1; fi
if grep -Eq 'sysbox-ce_.*\.deb|^verify |usermod' "$CALLS" || grep -Fq 'Setup complete' "$scratch/output"; then exit 1; fi
test ! -f "$STATE/sysbox"
test ! -f "$STATE/group"
test ! -e "$HOME/.baibysitter/config.sh"

# A failed workspace check never persists defaults or announces setup success.
fresh_fixture
if printf 'y\n' | MOCK_FAIL_PROBE=yes script -qefc '"$CLI" setup' /dev/null >"$scratch/output"; then exit 1; fi
test -x "$CLI"
test ! -e "$HOME/.baibysitter/config.sh"
test ! -e "$HOME/.local/bin/b9r"
test ! -e "$STATE/proxy"
if grep -Fq 'Setup complete' "$scratch/output"; then exit 1; fi

# HOME may itself use a symlink; filesystem identity still recognizes the install.
fresh_fixture
touch "$STATE/docker" "$STATE/sysbox" "$STATE/existing"
ln -s "$HOME" "$scratch/home-alias"
printf 'y\n' | HOME="$scratch/home-alias" script -qefc '"$CLI" setup' /dev/null >"$scratch/output"
test "$(readlink "$HOME/.local/bin/b9r")" = "$scratch/home-alias/.baibysitter/b9r"
grep -Fxq '# baibysitter PATH' "$HOME/.bashrc"

# Zsh PATH wiring follows ZDOTDIR, and only setup creates the command.
fresh_fixture
touch "$STATE/docker" "$STATE/sysbox" "$STATE/existing"
mkdir "$HOME/zsh"
printf 'y\n' | ZDOTDIR="$HOME/zsh" script -qefc 'SHELL=/bin/zsh "$CLI" setup' /dev/null >"$scratch/output"
grep -Fxq '# baibysitter PATH' "$HOME/zsh/.zshrc"
grep -Fxq '# baibysitter zsh integration' "$HOME/zsh/.zshrc"
grep -Fxq '# baibysitter active workspace' "$HOME/.bashrc"
if grep -Fq 'b9r.bash' "$HOME/zsh/.zshrc"; then exit 1; fi
# A Bash reached from Zsh needs the hook even when PATH is already correct.
fresh_fixture
touch "$STATE/docker" "$STATE/sysbox" "$STATE/existing"
printf 'y\n' | PATH="$HOME/.local/bin:$PATH" script -qefc 'SHELL=/bin/zsh "$CLI" setup' /dev/null >"$scratch/output"
grep -Fxq '# baibysitter active workspace' "$HOME/.bashrc"
if grep -Fq '# baibysitter PATH' "$HOME/.bashrc"; then exit 1; fi
grep -Fxq '# baibysitter zsh integration' "$HOME/.zshrc"
SHELL=/bin/zsh PATH="$HOME/.local/bin:$PATH" bash -ic 'test "$(type -t b9r)" = function && complete -p b9r | grep -Fq "_b9r_complete"' </dev/null
# Rerun setup without accumulating hooks.
printf '\n' | PATH="$HOME/.local/bin:$PATH" B9R_ENGINE=docker B9R_RUNTIME=sysbox \
    script -qefc 'SHELL=/bin/zsh "$CLI" setup' /dev/null >"$scratch/output"
test "$(grep -c '^# baibysitter active workspace$' "$HOME/.bashrc")" = 1
test "$(grep -c '^# baibysitter zsh integration$' "$HOME/.zshrc")" = 1
SHELL=/bin/zsh PATH="$HOME/.local/bin:$PATH" zsh -d -ic '(( $+functions[b9r] )) && [[ ${_comps[b9r]} == _b9r_zsh_complete ]]' </dev/null

# Even a non-Bash login must validate the startup file before provisioning.
fresh_fixture
mkdir "$HOME/.bashrc"
if printf 'y\n' | script -qefc 'SHELL=/bin/zsh "$CLI" setup' /dev/null >"$scratch/output"; then exit 1; fi
grep -Fq 'not a writable shell startup file' "$scratch/output"
test ! -e "$CALLS"
rmdir "$HOME/.bashrc"
fresh_fixture
mkdir "$HOME/.zshrc"
if printf 'y\n' | SHELL=/bin/bash script -qefc '"$CLI" setup' /dev/null >"$scratch/output"; then exit 1; fi
grep -Fq 'not a writable shell startup file' "$scratch/output"
test ! -e "$CALLS"
rmdir "$HOME/.zshrc"

# Development setup must not redirect an installed command.
fresh_fixture
touch "$STATE/docker" "$STATE/sysbox" "$STATE/existing"
mv "$HOME/.baibysitter" "$scratch/development"
mkdir -p "$HOME/.local/bin"
ln -s /operator/installed/b9r "$HOME/.local/bin/b9r"
printf 'y\n' | script -qefc '"$scratch/development/b9r" setup' /dev/null >"$scratch/output"
test "$(readlink "$HOME/.local/bin/b9r")" = /operator/installed/b9r
test ! -e "$HOME/.bashrc"
