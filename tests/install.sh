#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
trap 'printf "Installer fixture failed on line %s\n" "$LINENO" >&2; if [[ -f $scratch/output ]]; then tail -n 40 "$scratch/output" >&2; fi' ERR
export INSTALLER="$root/install.sh" HOME="$scratch/home" SHELL=/bin/bash STATE="$scratch/state"
export CALLS="$scratch/calls" REAL_GIT REAL_GREP REAL_STAT REAL_DPKG REAL_ID FIXTURE_USER
REAL_GIT=$(command -v git)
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
            git|jq) [[ -f $STATE/$2 ]]; return ;;
            docker|dockerd) [[ -f $STATE/docker ]]; return ;;
            sysbox-runc) [[ -f $STATE/sysbox ]]; return ;;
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
            git) printf '  Candidate: 1:2.47.3-0+deb13u1\n' ;;
            jq) printf '  Candidate: 1.7.1-6\n' ;;
            docker.io) printf '  Candidate: 26.1.5+dfsg1-9\n' ;;
            podman) printf '  Candidate: 5.4.2+ds1-2\n' ;;
            uidmap) printf '  Candidate: 1:4.17.4-2\n' ;;
            *) exit 99 ;;
        esac ;;
    sudo)
        [[ $1 == -- ]]
        shift
        printf 'sudo %s\n' "$*" >>"$CALLS"
        exec "$@" ;;
    apt-get)
        if [[ $* == '--simulate --no-remove install -- '* ]]; then
            [[ ${MOCK_UNSOLVABLE-} != yes ]]
            case "$*" in
                *' docker.io=26.1.5+dfsg1-9'|*' podman=5.4.2+ds1-2'|\
                *' podman=5.4.2+ds1-2 uidmap=1:4.17.4-2'|'--simulate --no-remove install -- uidmap=1:4.17.4-2') ;;
                *) exit 99 ;;
            esac
            exit
        fi
        [[ ${DEBIAN_FRONTEND-} == noninteractive && ${NEEDRESTART_MODE-} == l ]]
        case "$*" in
            '--no-remove -o Dpkg::Options::=--force-confold install -y -- git=1:2.47.3-0+deb13u1 jq=1.7.1-6')
                touch "$STATE/git" "$STATE/jq" ;;
            '--no-remove -o Dpkg::Options::=--force-confold install -y -- docker.io=26.1.5+dfsg1-9')
                [[ -f $STATE/clone ]]
                touch "$STATE/docker" ;;
            '--no-remove -o Dpkg::Options::=--force-confold install -y -- podman=5.4.2+ds1-2 uidmap=1:4.17.4-2')
                [[ -f $STATE/clone ]]
                touch "$STATE/podman" "$STATE/uidmap" ;;
            '--no-remove -o Dpkg::Options::=--force-confold install -y -- uidmap=1:4.17.4-2')
                [[ -f $STATE/clone && -f $STATE/podman ]]
                touch "$STATE/uidmap" ;;
            '--no-remove -o Dpkg::Options::=--force-confold install -y -- '/tmp/b9r-sysbox.*/sysbox-ce_0.7.2.linux_amd64.deb)
                [[ -f $STATE/docker && -f $STATE/checksum ]]
                touch "$STATE/sysbox" ;;
            *) exit 99 ;;
        esac ;;
    curl)
        [[ $* == *'https://github.com/nestybox/sysbox/releases/download/v0.7.2/sysbox-ce_0.7.2.linux_amd64.deb -o '* ]]
        printf 'download sysbox\n' >>"$CALLS"
        printf 'fixture package\n' >"${*: -1}" ;;
    sha256sum)
        [[ $* == --check ]]
        IFS=' ' read -r digest file
        [[ $digest == 50cde0e1124c2f028792ca66ab6b3949730ec38768dca1ef93d669802275ddd9 ]]
        [[ $file == sysbox-ce_0.7.2.linux_amd64.deb && -s $file && ${MOCK_BAD_CHECKSUM-} != yes ]]
        touch "$STATE/checksum" ;;
    git)
        [[ -f $STATE/git ]]
        if [[ $1 == clone ]]; then
            printf 'clone\n' >>"$CALLS"
            touch "$STATE/clone"
        fi
        exec "$REAL_GIT" "$@" ;;
    docker)
        [[ -f $STATE/docker ]]
        case "$*" in
            'context show') printf '%s\n' "${MOCK_CONTEXT:-default}" ;;
            *'ps --all --quiet') printf '%s' "${MOCK_CONTAINERS-}" ;;
            *'info --format '*)
                default=runc
                if [[ ${MOCK_CHANGE_DEFAULT-} == yes && -f $STATE/clone ]]; then default=sysbox-runc; fi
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
            *) exit 99 ;;
        esac ;;
    podman)
        [[ -f $STATE/podman ]]
        case "$*" in
            'info --format {{.Host.Security.Rootless}} {{.Host.ServiceIsRemote}}')
                # Podman info may initialize local state, so it must run after approval.
                if [[ ! -f $STATE/clone ]]; then printf 'unexpected early Podman info\n' >>"$CALLS"; exit 99; fi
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
for cmd in grep stat dpkg id apt-cache sudo apt-get curl sha256sum git docker podman getsubids usermod sg; do
    ln -s fixture "$scratch/bin/$cmd"
done

upstream="$scratch/upstream"
"$REAL_GIT" init -q --initial-branch=main "$upstream"
mkdir "$upstream/modules"
cp -a "$root/lib" "$upstream/"
touch "$upstream/modules/.fixture"
cat >"$upstream/b9r" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
[[ $* == 'setup --check' ]]
case "$B9R_ENGINE/$B9R_RUNTIME" in
    docker/*)
        [[ ${FIXTURE_SG-} == active || -f $STATE/existing ]]
        case "$B9R_RUNTIME" in
            sysbox) [[ -f $STATE/sysbox ]] ;;
            gvisor) [[ -f $STATE/runsc ]] ;;
            builtin) : ;;
            *) exit 99 ;;
        esac ;;
    podman/builtin) [[ ${FIXTURE_SG-} != active && -f $STATE/podman && ! -f $STATE/docker ]] ;;
    *) exit 99 ;;
esac
printf 'verify %s/%s\n' "$B9R_ENGINE" "$B9R_RUNTIME" >>"$CALLS"
printf '# Fixture: production setup --check is exercised by tests/setup.sh.\n' >"${0%/*}/config.sh"
STUB
chmod +x "$upstream/b9r"
"$REAL_GIT" -C "$upstream" add .
"$REAL_GIT" -C "$upstream" -c user.name=CI -c user.email=ci@example.invalid commit -qm fixture
"$REAL_GIT" -C "$upstream" branch task/wsl-fixture
"$REAL_GIT" config --global "url.file://$upstream.insteadOf" https://github.com/praml-dev/baibysitter.git

# No arguments. Asserts there were no simulated writes to the host or home directory.
unchanged() {
    test ! -e "$CALLS"
    test ! -e "$HOME/.local"
    test ! -e "$HOME/.baibysitter"
    test ! -e "$HOME/.bashrc"
}

for answer in '' n; do
    if printf '%s\n' "$answer" | script -qefc 'bash -s <"$INSTALLER"' /dev/null >"$scratch/output"; then exit 1; fi
    grep -Fq 'Baibysitter | Debian / Ubuntu install plan' "$scratch/output"
    grep -Fq 'root-level host access' "$scratch/output"
    grep -Fq 'Choice [1/2/y/N]' "$scratch/output"
    unchanged
done
if setsid -w bash -s <"$INSTALLER" >"$scratch/output" 2>&1; then exit 1; fi
grep -Fq 'a controlling terminal is required' "$scratch/output"
unchanged

if printf '\004' | script -qefc 'bash -s <"$INSTALLER"' /dev/null >"$scratch/output"; then exit 1; fi
grep -Fq 'installation declined; nothing was installed' "$scratch/output"
unchanged

for conflict in MOCK_SOCKET=active MOCK_UNAVAILABLE=docker.io MOCK_UNAVAILABLE=git MOCK_UNSOLVABLE=yes MOCK_ARCH=i386; do
    if printf 'y\nn\n' | env "$conflict" script -qefc 'bash -s <"$INSTALLER"' /dev/null >"$scratch/output"; then exit 1; fi
    if grep -Fq 'y  Apply this plan' "$scratch/output"; then exit 1; fi
    unchanged
done

# An install-link conflict must fail before any package or clone operations.
mkdir -p "$HOME/.local/bin"
touch "$HOME/.local/bin/b9r"
if printf 'y\n' | script -qefc 'bash -s <"$INSTALLER"' /dev/null >"$scratch/output"; then exit 1; fi
grep -Fq 'already exists. Move it before installing' "$scratch/output"
rm -r -- "$HOME/.local"
unchanged

# Use one response only. Assert exact mutations and order, including no package-list refresh.
printf 'yes\n' | script -qefc 'bash -s -- --branch task/wsl-fixture <"$INSTALLER"' /dev/null >"$scratch/output"
test "$("$REAL_GIT" -C "$HOME/.baibysitter" symbolic-ref --short HEAD)" = task/wsl-fixture
grep -Fq '(branch task/wsl-fixture)' "$scratch/output"
test "$(grep -cF 'y  Apply this plan' "$scratch/output")" = 1
if grep -Eq 'Engine to install|Runtime to install|Add .* local docker group\?' "$scratch/output"; then exit 1; fi
diff -u <(printf '%s\n' \
    'sudo env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l apt-get --no-remove -o Dpkg::Options::=--force-confold install -y -- git=1:2.47.3-0+deb13u1 jq=1.7.1-6' \
    'clone' \
    'sudo env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l apt-get --no-remove -o Dpkg::Options::=--force-confold install -y -- docker.io=26.1.5+dfsg1-9' \
    'sudo env -u DOCKER_HOST -u DOCKER_CONTEXT docker --host unix:///var/run/docker.sock info --format {{if .ServerVersion}}{{.ID}} {{.DefaultRuntime}}{{end}}' \
    'sudo env -u DOCKER_HOST -u DOCKER_CONTEXT docker --host unix:///var/run/docker.sock ps --all --quiet' \
    'download sysbox' \
    'sudo env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l apt-get --no-remove -o Dpkg::Options::=--force-confold install -y -- /tmp/b9r-sysbox.FIXTURE/sysbox-ce_0.7.2.linux_amd64.deb' \
    "sudo usermod -aG docker -- $FIXTURE_USER" \
    'verify docker/sysbox') <(awk '{ sub("/tmp/b9r-sysbox[.][^/]+/", "/tmp/b9r-sysbox.FIXTURE/"); print }' "$CALLS")
test "$(readlink "$HOME/.local/bin/b9r")" = "$HOME/.baibysitter/b9r"
test -f "$HOME/.baibysitter/config.sh"
grep -qx '# baibysitter PATH' "$HOME/.bashrc"
grep -q 'Setup complete' "$scratch/output"

# No arguments. Reset the isolated fixture paths between apply scenarios.
fresh_fixture() {
    rm -rf -- "$HOME/.baibysitter" "$HOME/.local" "$HOME/.bashrc" "$STATE"
    rm -f -- "$CALLS"
    mkdir "$STATE"
}

# Cancel after changing the engine; even a recalculated valid plan cannot mutate the host.
fresh_fixture
if printf '1\n2\nn\n' | script -qefc 'bash -s <"$INSTALLER"' /dev/null >"$scratch/output"; then exit 1; fi
test "$(grep -cF 'Baibysitter | Debian / Ubuntu install plan' "$scratch/output")" = 2
grep -Eq '^  1 Engine +podman$' <(tr -d '\r' <"$scratch/output")
grep -Eq '^  2 Runtime +builtin$' <(tr -d '\r' <"$scratch/output")
grep -Eq '^    (git|git=)[^[:space:]]*$' <(tr -d '\r' <"$scratch/output")
grep -Eq '^    jq=[^[:space:]]*$' <(tr -d '\r' <"$scratch/output")
grep -Fq '    plus dependencies' "$scratch/output"
grep -Fq 'uidmap=1:4.17.4-2' "$scratch/output"
unchanged

# A complete backend plan states explicitly that no APT packages are needed.
fresh_fixture
touch "$STATE/git" "$STATE/jq" "$STATE/docker" "$STATE/sysbox"
if printf 'n\n' | script -qefc 'bash -s <"$INSTALLER"' /dev/null >"$scratch/output"; then exit 1; fi
grep -Fq 'APT packages: none' "$scratch/output"
unchanged

# A selected backend without its prerequisites cannot apply.
fresh_fixture
if printf '1\n2\ny\nn\n' | MOCK_SUBIDS=missing script -qefc 'bash -s <"$INSTALLER"' /dev/null >"$scratch/output"; then exit 1; fi
grep -Fq 'needs subordinate UID and GID ranges' "$scratch/output"
test "$(grep -cF 'y  Apply this plan' "$scratch/output")" = 1
unchanged

# Podman may replace an unavailable Docker plan; only the final pins are installed.
printf '1\n2\n2\ny\n' | MOCK_UNAVAILABLE=docker.io script -qefc 'bash -s <"$INSTALLER"' /dev/null >"$scratch/output"
grep -Fq 'No APT candidate for docker.io' "$scratch/output"
grep -Fq 'Podman supports only builtin.' "$scratch/output"
grep -Fxq 'sudo env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l apt-get --no-remove -o Dpkg::Options::=--force-confold install -y -- podman=5.4.2+ds1-2 uidmap=1:4.17.4-2' "$CALLS"
grep -Fxq 'verify podman/builtin' "$CALLS"
if grep -Eq 'docker|sysbox|usermod' "$CALLS"; then exit 1; fi

# An existing local rootless Podman backend needs only checkout and verification.
fresh_fixture
touch "$STATE/git" "$STATE/jq" "$STATE/podman" "$STATE/uidmap"
if printf 'n\n' | B9R_ENGINE=podman script -qefc 'bash -s <"$INSTALLER"' /dev/null >"$scratch/output"; then exit 1; fi
grep -Fq 'y  Apply this plan' "$scratch/output"
unchanged
printf 'y\n' | B9R_ENGINE=podman script -qefc 'bash -s <"$INSTALLER"' /dev/null >"$scratch/output"
grep -Fq 'Reuse installed Podman after verifying it is local and rootless' "$scratch/output"
diff -u <(printf 'clone\nverify podman/builtin\n') "$CALLS"

# An explicit connection override must not get an install plan.
fresh_fixture
touch "$STATE/git" "$STATE/jq" "$STATE/podman" "$STATE/uidmap"
if printf 'y\nn\n' | B9R_ENGINE=podman CONTAINER_CONNECTION=fixture \
    script -qefc 'bash -s <"$INSTALLER"' /dev/null >"$scratch/output"; then exit 1; fi
grep -Fq 'without a connection override' "$scratch/output"
if grep -Fq 'y  Apply this plan' "$scratch/output"; then exit 1; fi
unchanged

# Reject a rootful or remote backend before installing even an approved helper.
for mode in 'false false' 'true true'; do
    fresh_fixture
    touch "$STATE/git" "$STATE/jq" "$STATE/podman"
    if printf 'y\n' | B9R_ENGINE=podman MOCK_PODMAN_MODE="$mode" \
        script -qefc 'bash -s <"$INSTALLER"' /dev/null >"$scratch/output"; then exit 1; fi
    grep -Fq 'did not select a working local rootless engine' "$scratch/output"
    diff -u <(printf 'clone\n') "$CALLS"
    test ! -f "$HOME/.baibysitter/config.sh"
done

# Missing helpers can be approved without reinstalling Podman.
fresh_fixture
touch "$STATE/git" "$STATE/jq" "$STATE/podman"
printf 'y\n' | B9R_ENGINE=podman script -qefc 'bash -s <"$INSTALLER"' /dev/null >"$scratch/output"
diff -u <(printf '%s\n' 'clone' \
    'sudo env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l apt-get --no-remove -o Dpkg::Options::=--force-confold install -y -- uidmap=1:4.17.4-2' \
    'verify podman/builtin') "$CALLS"

# Switching just the runtime retains Docker, but never downloads or installs Sysbox.
fresh_fixture
printf '2\n2\ny\n' | script -qefc 'bash -s <"$INSTALLER"' /dev/null >"$scratch/output"
grep -Fxq 'verify docker/builtin' "$CALLS"
if grep -Fq 'sysbox' "$CALLS"; then exit 1; fi

# Debian and Ubuntu hosts can reuse registered runtimes even with existing containers.
for scenario in debian/sysbox ubuntu/gvisor; do
    fresh_fixture
    distro=${scenario%/*} runtime=${scenario#*/}
    touch "$STATE/git" "$STATE/jq" "$STATE/docker" "$STATE/existing"
    if [[ $runtime == sysbox ]]; then touch "$STATE/sysbox"; else touch "$STATE/runsc"; fi
    printf 'y\n' | env MOCK_DISTRO="$distro" MOCK_CONTAINERS=existing-workload B9R_RUNTIME="$runtime" \
        script -qefc 'bash -s <"$INSTALLER"' /dev/null >"$scratch/output"
    grep -Fq 'Reuse installed Docker without package changes' "$scratch/output"
    diff -u <(printf 'clone\nverify docker/%s\n' "$runtime") "$CALLS"
done

# An existing engine without Sysbox defers vendor installation but allows selecting builtin.
fresh_fixture
touch "$STATE/git" "$STATE/jq" "$STATE/docker" "$STATE/existing"
printf 'y\n2\n2\ny\n' | MOCK_CONTAINERS=existing-workload script -qefc 'bash -s <"$INSTALLER"' /dev/null >"$scratch/output"
grep -Fq 'No containers will be removed.' "$scratch/output"
diff -u <(printf 'clone\nverify docker/builtin\n') "$CALLS"

# If nobody is using the existing daemon, the approved plan may add Sysbox but not upgrade Docker.
fresh_fixture
touch "$STATE/git" "$STATE/jq" "$STATE/docker" "$STATE/existing"
printf 'y\n' | script -qefc 'bash -s <"$INSTALLER"' /dev/null >"$scratch/output"
grep -Fxq 'verify docker/sysbox' "$CALLS"
grep -Fxq 'download sysbox' "$CALLS"
if grep -Eq 'apt-get .*docker.io=|usermod|docker (rm|prune)' "$CALLS"; then exit 1; fi

# Never keep applying the plan if the effective daemon default has changed.
fresh_fixture
touch "$STATE/git" "$STATE/jq" "$STATE/docker" "$STATE/existing" "$STATE/sysbox"
if printf 'y\n' | MOCK_CHANGE_DEFAULT=yes script -qefc 'bash -s <"$INSTALLER"' /dev/null >"$scratch/output"; then exit 1; fi
grep -Fq 'default runtime changed after approval' "$scratch/output"
diff -u <(printf 'clone\n') "$CALLS"
test ! -e "$HOME/.baibysitter/config.sh"

# A daemon default change during vendor maintenance also stops setup verification.
fresh_fixture
touch "$STATE/git" "$STATE/jq" "$STATE/docker" "$STATE/existing"
if printf 'y\n' | MOCK_CHANGE_AFTER_VENDOR=yes script -qefc 'bash -s <"$INSTALLER"' /dev/null >"$scratch/output"; then exit 1; fi
grep -Fq 'default runtime changed; setup verification was stopped' "$scratch/output"
if grep -Eq '^verify |usermod|docker (rm|prune)' "$CALLS"; then exit 1; fi
test ! -e "$HOME/.baibysitter/config.sh"

# A changed daemon state or failed checksum stops before Sysbox installation and enrollment.
for failure in MOCK_BAD_CHECKSUM=yes MOCK_CONTAINERS=unrelated; do
    fresh_fixture
    if printf 'y\n' | env "$failure" script -qefc 'bash -s <"$INSTALLER"' /dev/null >"$scratch/output"; then exit 1; fi
    grep -Fq 'setup did not finish. Approved changes already made were kept' "$scratch/output"
    test ! -f "$STATE/sysbox"
    test ! -f "$STATE/group"
    test ! -e "$HOME/.baibysitter/config.sh"
    if [[ $failure == MOCK_CONTAINERS=* ]]; then
        grep -Fq 'the local Docker daemon has containers' "$scratch/output"
        if grep -Fq 'download sysbox' "$CALLS"; then exit 1; fi
    fi
done
