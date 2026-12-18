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
unset B9R_ENGINE B9R_RUNTIME DOCKER_HOST DOCKER_CONTEXT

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
        esac
    fi
    builtin command "$@"
}
STUB

cat >"$scratch/bin/fixture" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
case "${0##*/}" in
    uname) [[ $* == -r ]]; printf '%s\n' '6.6.87.2-microsoft-standard-WSL2' ;;
    grep)
        if [[ $* == '-qx ID=debian /etc/os-release' ]]; then exit 0; fi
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
            *) exit 99 ;;
        esac ;;
    sudo)
        [[ $1 == -- ]]
        shift
        printf 'sudo %s\n' "$*" >>"$CALLS"
        exec "$@" ;;
    apt-get)
        if [[ $* == '--simulate --no-remove install -- '* ]]; then
            [[ $* == *' docker.io=26.1.5+dfsg1-9' && ${MOCK_UNSOLVABLE-} != yes ]]
            exit
        fi
        [[ ${DEBIAN_FRONTEND-} == noninteractive && ${NEEDRESTART_MODE-} == l ]]
        case "$*" in
            '--no-remove -o Dpkg::Options::=--force-confold install -y -- git=1:2.47.3-0+deb13u1 jq=1.7.1-6')
                touch "$STATE/git" "$STATE/jq" ;;
            '--no-remove -o Dpkg::Options::=--force-confold install -y -- docker.io=26.1.5+dfsg1-9')
                [[ -f $STATE/clone ]]
                touch "$STATE/docker" ;;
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
            '--host unix:///var/run/docker.sock ps --all --quiet') printf '%s' "${MOCK_CONTAINERS-}" ;;
            info) [[ ${FIXTURE_SG-} == active ]] || { printf 'Docker socket: permission denied\n' >&2; exit 1; } ;;
            *) exit 99 ;;
        esac ;;
    usermod)
        [[ $* == "-aG docker -- $FIXTURE_USER" && -f $STATE/sysbox ]]
        touch "$STATE/group" ;;
    sg)
        [[ $1 == docker && $2 == -c && -f $STATE/group ]]
        export FIXTURE_SG=active
        exec /bin/sh -c "$3" ;;
    *) exit 99 ;;
esac
STUB
chmod +x "$scratch/bin/fixture"
for cmd in uname grep stat dpkg id apt-cache sudo apt-get curl sha256sum git docker usermod sg; do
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
[[ $* == 'setup --check' && $B9R_ENGINE == docker && $B9R_RUNTIME == sysbox && ${FIXTURE_SG-} == active ]]
printf 'verify backend\n' >>"$CALLS"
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
    grep -Fq 'Baibysitter | Debian WSL2 install plan' "$scratch/output"
    grep -Fq 'root-level host access' "$scratch/output"
    grep -Fq 'Apply this plan? [y/N]' "$scratch/output"
    unchanged
done
if setsid -w bash -s <"$INSTALLER" >"$scratch/output" 2>&1; then exit 1; fi
grep -Fq 'a controlling terminal is required' "$scratch/output"
unchanged

if printf '\004' | script -qefc 'bash -s <"$INSTALLER"' /dev/null >"$scratch/output"; then exit 1; fi
grep -Fq 'installation declined; nothing was installed' "$scratch/output"
unchanged

for conflict in MOCK_SOCKET=active MOCK_UNAVAILABLE=docker.io MOCK_UNAVAILABLE=git MOCK_UNSOLVABLE=yes MOCK_ARCH=i386; do
    if printf 'y\n' | env "$conflict" script -qefc 'bash -s <"$INSTALLER"' /dev/null >"$scratch/output"; then exit 1; fi
    if grep -Fq 'Apply this plan?' "$scratch/output"; then exit 1; fi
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
test "$(grep -cF 'Apply this plan? [y/N]' "$scratch/output")" = 1
if grep -Eq 'Engine to install|Runtime to install|Add .* local docker group\?' "$scratch/output"; then exit 1; fi
diff -u <(printf '%s\n' \
    'sudo env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l apt-get --no-remove -o Dpkg::Options::=--force-confold install -y -- git=1:2.47.3-0+deb13u1 jq=1.7.1-6' \
    'clone' \
    'sudo env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l apt-get --no-remove -o Dpkg::Options::=--force-confold install -y -- docker.io=26.1.5+dfsg1-9' \
    'sudo env -u DOCKER_HOST -u DOCKER_CONTEXT docker --host unix:///var/run/docker.sock ps --all --quiet' \
    'download sysbox' \
    'sudo env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l apt-get --no-remove -o Dpkg::Options::=--force-confold install -y -- /tmp/b9r-sysbox.FIXTURE/sysbox-ce_0.7.2.linux_amd64.deb' \
    "sudo usermod -aG docker -- $FIXTURE_USER" \
    'verify backend') <(awk '{ sub("/tmp/b9r-sysbox[.][^/]+/", "/tmp/b9r-sysbox.FIXTURE/"); print }' "$CALLS")
test "$(readlink "$HOME/.local/bin/b9r")" = "$HOME/.baibysitter/b9r"
test -f "$HOME/.baibysitter/config.sh"
grep -qx '# baibysitter PATH' "$HOME/.bashrc"
grep -q 'Setup complete' "$scratch/output"

# A changed daemon state or failed checksum stops before Sysbox installation and enrollment.
for failure in MOCK_BAD_CHECKSUM=yes MOCK_CONTAINERS=unrelated; do
    rm -rf -- "$HOME/.baibysitter" "$HOME/.local" "$HOME/.bashrc" "$STATE"
    rm -f -- "$CALLS"
    mkdir "$STATE"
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
