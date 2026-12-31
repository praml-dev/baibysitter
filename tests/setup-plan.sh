#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
source "$root/lib/defaults.sh"
export SYSBOX_RELEASE=$B9R_DEFAULT_SYSBOX_RELEASE
export SYSBOX_DOWNLOAD_BASE=$B9R_DEFAULT_SYSBOX_DOWNLOAD_BASE
export SYSBOX_AMD64_SHA256=$B9R_DEFAULT_SYSBOX_AMD64_SHA256
export GVISOR_KEY_URL=$B9R_DEFAULT_GVISOR_SIGNING_KEY_URL
export DOCKER_PINS='docker-ce=5:29.10.2-1 docker-ce-cli=5:29.10.2-1 containerd.io=2.4.3-1 docker-buildx-plugin=0.30.1-1 docker-compose-plugin=5.8.1-1'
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
runsc_registered() {
    [[ -f $STATE/runsc && ( ${MOCK_GVISOR_REGISTER-} != yes || -f $STATE/runsc-registered ) ]]
}
sysbox_registered() {
    [[ -f $STATE/sysbox && ${MOCK_SYSBOX_UNREGISTERED-} != yes ]]
}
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
        if [[ ${*: -1} == python3-yaml && ${MOCK_MISSING_YAML-} == yes && ! -f $STATE/python3-yaml ]]; then
            exit 1
        elif [[ ${*: -1} =~ ^(git|curl|ca-certificates|gnupg|login|passwd|python3-yaml)$ ]]; then
            printf 'installed 1.0\n'
        elif [[ ${*: -1} == runsc && -f $STATE/runsc-package ]]; then
            printf 'installed %s\n' "$(cat "$STATE/runsc-package")"
        elif [[ -n ${MOCK_DOCKER_PACKAGE-} && ${*: -1} == "$MOCK_DOCKER_PACKAGE" ]]; then
            printf 'installed 26.1.5+dfsg1-9\n'
        elif [[ ${*: -1} == docker-ce && -f $STATE/docker-package ]]; then
            printf 'installed 5:29.10.2-1\n'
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
        source /etc/os-release
        url="https://download.docker.com/linux/$ID"
        official=true
        if [[ ${MOCK_DOCKER_SOURCE_MISSING-} == yes && ! -f $STATE/docker-source ]]; then official=false; fi
        if [[ $# == 1 ]]; then
            if [[ $official == true ]]; then
                printf ' 500 %s %s/stable amd64 Packages\n' "$url" "$VERSION_CODENAME"
            fi
            exit 0
        fi
        if [[ ${MOCK_UNAVAILABLE-} == "$2" ]]; then printf '  Candidate: (none)\n'; exit 0; fi
        case "$2" in
            docker.io) printf '  Candidate: 26.1.5+dfsg1-9\n' ;;
            docker-buildx) printf '  Candidate: 0.13.1+ds1-3\n' ;;
            docker-ce|docker-ce-cli|containerd.io|docker-buildx-plugin|docker-compose-plugin)
                if [[ $official == false ]]; then printf '  Candidate: (none)\n'; exit 0; fi
                for pin in $DOCKER_PINS; do
                    if [[ ${pin%%=*} == "$2" ]]; then candidate=${pin#*=}; break; fi
                done
                if [[ ${MOCK_OLD_COMPOSE-} == yes && $2 == docker-compose-plugin ]]; then candidate=2.26.1-1; fi
                if [[ ${MOCK_OLD_DOCKER-} == yes && $2 == docker-ce ]]; then candidate=5:27.5.1-1; fi
                printf '  Candidate: %s\n     %s 500\n        500 %s %s/stable amd64 Packages\n' \
                    "$candidate" "$candidate" "$url" "$VERSION_CODENAME"
                if [[ ${MOCK_AMBIGUOUS-} == "$2" ]]; then
                    printf '        500 https://mirror.example.invalid %s/stable amd64 Packages\n' "$VERSION_CODENAME"
                fi ;;
            podman) printf '  Candidate: 5.4.2+ds1-2\n' ;;
            uidmap) printf '  Candidate: 1:4.17.4-2\n' ;;
            runsc)
                if [[ ${MOCK_GVISOR_SOURCE_MISSING-} == yes && ! -f $STATE/gvisor-source ]]; then
                    printf '  Candidate: (none)\n'
                    exit 0
                fi
                printf '%s\n' 'runsc:' '  Candidate: 20261226.0' '  Version table:' \
                    '     20261226.0 500' '        500 https://storage.googleapis.com/gvisor/releases release/main amd64 Packages' ;;
            *) exit 99 ;;
        esac ;;
    sudo)
        [[ $1 == -- ]]
        shift
        if [[ $* == 'mkdir -p -- /etc/apt/keyrings' ]]; then
            # Never access the real host APT files.
            exit 0
        fi
        if [[ $1 == bash && $2 == -c && $4 == b9r-docker-source ]]; then
            [[ $6 == /etc/apt/keyrings/b9r-docker.asc && $8 == /etc/apt/sources.list.d/b9r-docker.sources ]]
            cp "$5" "$STATE/docker-key"
            cp "$7" "$STATE/docker-source"
            printf 'add official docker source\n' >>"$CALLS"
            exit 0
        fi
        if [[ $1 == bash && $2 == -c && $4 == b9r-gvisor ]]; then
            [[ $6 == /etc/apt/keyrings/b9r-gvisor.gpg && $8 == /etc/apt/sources.list.d/b9r-gvisor.list ]]
            cp "$5" "$STATE/gvisor-key"
            cp "$7" "$STATE/gvisor-source"
            printf 'add official gVisor source\n' >>"$CALLS"
            exit 0
        fi
        printf 'sudo %s\n' "$*" >>"$CALLS"
        exec "$@" ;;
    apt-get)
        if [[ $* == update || $* == "-o APT::Update::Error-Mode=any update" ]]; then exit 0; fi
        if [[ $* == '--simulate --no-remove install -- '* ]]; then
            [[ ${MOCK_UNSOLVABLE-} != yes ]]
            case "$*" in
                "--simulate --no-remove install -- $DOCKER_PINS"|\
                '--simulate --no-remove install -- docker-buildx=0.13.1+ds1-3'|\
                '--simulate --no-remove install -- docker-buildx-plugin=0.30.1-1'|*' podman=5.4.2+ds1-2'|\
                *' podman=5.4.2+ds1-2 uidmap=1:4.17.4-2'|'--simulate --no-remove install -- uidmap=1:4.17.4-2') ;;
                *) exit 99 ;;
            esac
            exit
        fi
        [[ ${DEBIAN_FRONTEND-} == noninteractive && ${NEEDRESTART_MODE-} == l ]]
        case "$*" in
            '--no-upgrade --no-remove -o Dpkg::Options::=--force-confold install -y -- python3-yaml')
                touch "$STATE/python3-yaml" ;;
            "--no-remove -o Dpkg::Options::=--force-confold install -y -- $DOCKER_PINS")
                touch "$STATE/docker" "$STATE/docker-package" "$STATE/buildx" "$STATE/compose" ;;
            '--no-remove -o Dpkg::Options::=--force-confold install -y -- docker-buildx=0.13.1+ds1-3'|\
            '--no-remove -o Dpkg::Options::=--force-confold install -y -- docker-buildx-plugin=0.30.1-1')
                [[ -f $STATE/docker ]]
                touch "$STATE/buildx" ;;
            '--no-remove -o Dpkg::Options::=--force-confold install -y -- docker-compose-plugin=5.8.1-1')
                [[ -f $STATE/docker ]]
                touch "$STATE/compose" ;;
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
        if [[ $* == *"https://download.docker.com/linux/"*"/gpg -o "* ]]; then
            printf 'download official docker key\n' >>"$CALLS"
            printf 'fixture key\n' >"${*: -1}"
            exit 0
        fi
        if [[ $* == "-fsSL --retry 3 $GVISOR_KEY_URL -o "* ]]; then
            printf 'download official gVisor key\n' >>"$CALLS"
            printf 'fixture key\n' >"${*: -1}"
            exit 0
        fi
        [[ $* == *"$SYSBOX_DOWNLOAD_BASE/v$SYSBOX_RELEASE/sysbox-ce_${SYSBOX_RELEASE}.linux_amd64.deb -o "* ]]
        printf 'download sysbox\n' >>"$CALLS"
        printf 'fixture package\n' >"${*: -1}" ;;
    sha256sum)
        [[ $* == --check ]]
        IFS=' ' read -r digest file
        [[ $digest == "$SYSBOX_AMD64_SHA256" ]]
        [[ $file == "sysbox-ce_${SYSBOX_RELEASE}.linux_amd64.deb" && -s $file && ${MOCK_BAD_CHECKSUM-} != yes ]]
        touch "$STATE/checksum" ;;
    gpg)
        [[ $1 == --homedir && $3 == --batch && $4 == --dearmor && $5 == -o && -s $7 ]]
        cp -- "$7" "$6" ;;
    runsc)
        [[ $* == 'install --clobber=false' && -f $STATE/runsc ]]
        touch "$STATE/runsc-registered" ;;
    systemctl)
        case "$*" in
            'is-active --quiet docker') ;;
            'reload docker') [[ -f $STATE/runsc-registered ]] ;;
            *) exit 99 ;;
        esac ;;
    docker)
        [[ -f $STATE/docker ]]
        case "$*" in
            'compose version --short')
                if [[ ${MOCK_COMPOSE_LOST-} == yes && -f $STATE/sysbox ]]; then exit 1; fi
                [[ ${MOCK_COMPOSE_MISSING-} != yes || -f $STATE/compose ]] || exit 1
                [[ -f $STATE/compose || -f $STATE/existing ]] || exit 1
                printf 'v5.8.1\n' ;;
            'context show') printf '%s\n' "${MOCK_CONTEXT:-default}" ;;
            'buildx version')
                [[ -f $STATE/buildx || ( -f $STATE/existing && ${MOCK_BUILDX_MISSING-} != yes ) ]] || exit 1
                printf 'fixture buildx\n' ;;
            *'ps --all --quiet')
                printf 'docker %s\n' "$*" >>"$CALLS"
                if [[ -f $STATE/containers ]]; then cat "$STATE/containers"; fi ;;
            'info --format {{if .ServerVersion}}{{println "server"}}{{range $name, $value := .Runtimes}}{{println $name}}{{end}}{{end}}')
                printf 'server\nrunc\n'
                if sysbox_registered; then printf 'sysbox-runc\n'; fi
                if runsc_registered; then printf 'runsc\n'; fi ;;
            *'info --format '*)
                default=runc
                if [[ ${MOCK_CHANGE_DEFAULT-} == yes && $* != *'.Runtimes'* ]]; then default=sysbox-runc; fi
                if [[ ${MOCK_CHANGE_AFTER_VENDOR-} == yes && -f $STATE/sysbox ]]; then default=sysbox-runc; fi
                printf 'fixture-daemon %s' "$default"
                if [[ $* == *'.Runtimes'* ]]; then
                    printf ' runc'
                    if sysbox_registered; then printf ' sysbox-runc'; fi
                    if runsc_registered; then printf ' runsc'; fi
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
for cmd in grep stat dpkg dpkg-query id apt-cache sudo apt-get curl sha256sum gpg runsc systemctl docker podman getsubids usermod sg; do
    ln -s fixture "$scratch/bin/$cmd"
done

# No arguments. Reset the isolated installed checkout and simulated host.
fresh_fixture() {
    rm -rf -- "$HOME/.baibysitter" "$HOME/.local" "$HOME/.bashrc" "$HOME/.zshrc" "$STATE"
    rm -f -- "$CALLS"
    mkdir "$STATE" "$HOME/.baibysitter"
    cp -a "$root/b9r" "$root/lib" "$root/modules" "$root/proxies" "$root/images" "$root/hooks" "$HOME/.baibysitter/"
    printf 'exit 0\n' >"$HOME/.baibysitter/proxies/git/build.sh"
    cat >"$HOME/.baibysitter/modules/llm-proxy" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
    chmod +x "$HOME/.baibysitter/modules/llm-proxy"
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
                runsc) [[ -f $STATE/runsc ]] ;;
                runc) : ;;
                *) return 99 ;;
            esac ;;
        podman/runc) [[ ${FIXTURE_SG-} != active && -f $STATE/podman && ! -f $STATE/docker ]] ;;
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
    grep -Fq 'Choice [1/y/N]' "$scratch/output"
    grep -Fq 'and its signing key if missing' "$scratch/output"
    if grep -Eq '⌛|✅|❌' "$scratch/output"; then exit 1; fi
    unchanged
done
if setsid -w "$CLI" setup >"$scratch/output" 2>&1; then exit 1; fi
grep -Fq 'No controlling terminal' "$scratch/output"
unchanged

if printf '\004' | script -qefc '"$CLI" setup' /dev/null >"$scratch/output"; then exit 1; fi
grep -Fq 'setup declined; nothing was installed' "$scratch/output"
unchanged

for conflict in MOCK_SOCKET=active MOCK_ARCH=i386; do
    if printf 'y\nn\n' | env "$conflict" script -qefc '"$CLI" setup' /dev/null >"$scratch/output"; then exit 1; fi
    if grep -Fq 'y  Apply this plan' "$scratch/output"; then exit 1; fi
    unchanged
done

# The approved fresh-host plan refreshes metadata, but never installs a
# missing, obsolete, ambiguous, or unsatisfiable package set.
for conflict in MOCK_UNAVAILABLE=docker-ce-cli MOCK_UNAVAILABLE=docker-compose-plugin MOCK_UNSOLVABLE=yes MOCK_OLD_COMPOSE=yes MOCK_OLD_DOCKER=yes MOCK_AMBIGUOUS=docker-ce; do
    fresh_fixture
    if printf 'y\ny\n' | env "$conflict" script -qefc '"$CLI" setup' /dev/null >"$scratch/output"; then exit 1; fi
    diff -u <(printf 'sudo apt-get -o APT::Update::Error-Mode=any update\n') "$CALLS"
    test ! -e "$STATE/docker"
    test ! -e "$HOME/.baibysitter/config.sh"
done

# Declining the first-host plan never writes a source, downloads a key or installs packages.
fresh_fixture
if printf 'n\n' | MOCK_DOCKER_SOURCE_MISSING=yes script -qefc '"$CLI" setup' /dev/null >"$scratch/output"; then exit 1; fi
unchanged
test ! -e "$STATE/docker-source"
test ! -e "$STATE/docker"

# One plan approval adds the disclosed source and installs the validated pins.
fresh_fixture
printf 'y\n' | MOCK_DOCKER_SOURCE_MISSING=yes script -qefc '"$CLI" setup' /dev/null >"$scratch/output"
(
    source /etc/os-release
    grep -Fxq "URIs: https://download.docker.com/linux/$ID" "$STATE/docker-source"
    grep -Fxq "Suites: $VERSION_CODENAME" "$STATE/docker-source"
)
grep -Fxq 'Architectures: amd64' "$STATE/docker-source"
grep -Fxq 'Signed-By: /etc/apt/keyrings/b9r-docker.asc' "$STATE/docker-source"
grep -Fq "Installing official Docker packages: $DOCKER_PINS" "$scratch/output"
if grep -Eq 'signing key\?|Install official Docker packages:' "$scratch/output"; then exit 1; fi
test -f "$STATE/docker"
test -f "$HOME/.baibysitter/config.sh"
fresh_fixture

# The explicit component keeps separate prompts for the source and packages.
if printf 'n\n' | MOCK_DOCKER_SOURCE_MISSING=yes script -qefc '"$CLI" setup --component docker' /dev/null >"$scratch/output"; then exit 1; fi
grep -Fq 'and its signing key?' "$scratch/output"
diff -u <(printf 'sudo apt-get -o APT::Update::Error-Mode=any update\n') "$CALLS"
test ! -e "$STATE/docker-source"
fresh_fixture
printf 'y\ny\n' | MOCK_DOCKER_SOURCE_MISSING=yes script -qefc '"$CLI" setup --component docker' /dev/null >"$scratch/output"
grep -Fxq 'add official docker source' "$CALLS"
grep -Fxq "sudo env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l apt-get --no-remove -o Dpkg::Options::=--force-confold install -y -- $DOCKER_PINS" "$CALLS"
test -f "$STATE/compose"
test -f "$STATE/buildx"
test ! -e "$HOME/.baibysitter/config.sh"
test ! -e "$STATE/group"
fresh_fixture

# Command conflicts fail before package operations.
mkdir -p "$HOME/.local/bin"
touch "$HOME/.local/bin/b9r"
if printf 'y\n' | script -qefc '"$CLI" setup' /dev/null >"$scratch/output"; then exit 1; fi
grep -Fq 'already exists. Move it before setting up' "$scratch/output"
rm -r -- "$HOME/.local"
unchanged

# A preconfigured source is reused. Missing common packages are installed first.
printf 'yes\n' | MOCK_MISSING_YAML=yes script -qefc '"$CLI" setup' /dev/null >"$scratch/output"
test "$(grep -cF 'y  Apply this plan' "$scratch/output")" = 1
grep -Fq '    python3-yaml' "$scratch/output"
test -f "$STATE/python3-yaml"
if grep -Eq 'Engine to install|Runtime to install|Add .* local docker group\?' "$scratch/output"; then exit 1; fi
diff -u <(printf '%s\n' \
    'sudo apt-get update' \
    'sudo env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l apt-get --no-upgrade --no-remove -o Dpkg::Options::=--force-confold install -y -- python3-yaml' \
    'sudo apt-get -o APT::Update::Error-Mode=any update' \
    "sudo env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l apt-get --no-remove -o Dpkg::Options::=--force-confold install -y -- $DOCKER_PINS" \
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
grep -Fq '✅ Setup complete' "$scratch/output"
grep -Fq 'Sign out and back in to activate Docker group access' "$scratch/output"
grep -Fq 'run: b9r help' "$scratch/output"
printf '\n' | B9R_ENGINE=docker B9R_RUNTIME=sysbox script -qefc '"$CLI" setup' /dev/null >"$scratch/output"
test "$(grep -c '^# baibysitter PATH$' "$HOME/.bashrc")" = 1
test "$(grep -c '^# baibysitter active workspace$' "$HOME/.bashrc")" = 1
test "$(readlink "$HOME/.local/bin/b9r")" = "$HOME/.baibysitter/b9r"
grep -Fq 'Setup complete' "$scratch/output"

# Cancel after changing the runtime; a recalculated plan cannot mutate the host.
fresh_fixture
if printf '1\n2\nn\n' | script -qefc '"$CLI" setup' /dev/null >"$scratch/output"; then exit 1; fi
test "$(grep -cF 'Baibysitter | Debian / Ubuntu install plan' "$scratch/output")" = 2
grep -Eq '^  1 Runtime +runc$' <(tr -d '\r' <"$scratch/output")
grep -Fq 'runsc   gVisor;' "$scratch/output"
grep -Fq 'runc    Standard Docker runtime;' "$scratch/output"
unchanged

# A complete backend plan states explicitly that no APT packages are needed.
fresh_fixture
touch "$STATE/docker" "$STATE/sysbox" "$STATE/existing"
if printf 'n\n' | script -qefc '"$CLI" setup' /dev/null >"$scratch/output"; then exit 1; fi
grep -Fq 'APT packages: none' "$scratch/output"
unchanged

# Paused engine must fail before even planning host changes.
fresh_fixture
if B9R_ENGINE=podman script -qefc '"$CLI" setup' /dev/null >"$scratch/output"; then exit 1; fi
grep -Fq 'support is paused' "$scratch/output"
unchanged

# Switching just the runtime retains Docker, but never downloads or installs Sysbox.
fresh_fixture
printf '1\n2\ny\ny\n' | script -qefc '"$CLI" setup' /dev/null >"$scratch/output"
grep -Fxq 'verify docker/runc' "$CALLS"
if grep -Fq 'sysbox' "$CALLS"; then exit 1; fi

# No arguments. Model an accessible daemon with running and stopped workloads.
existing_docker() {
    touch "$STATE/docker" "$STATE/existing"
    printf '%s\n' running-workload stopped-workload >"$STATE/containers"
}

# The plan discloses missing Compose before approval and installs it before probing.
fresh_fixture
existing_docker
touch "$STATE/sysbox"
if printf 'n\n' | env MOCK_DOCKER_PACKAGE=docker-ce MOCK_COMPOSE_MISSING=yes \
    script -qefc '"$CLI" setup' /dev/null >"$scratch/output"; then exit 1; fi
grep -Fq '    docker-compose-plugin' "$scratch/output"
unchanged
test ! -e "$STATE/compose"
printf 'y\n' | env MOCK_DOCKER_PACKAGE=docker-ce MOCK_COMPOSE_MISSING=yes \
    script -qefc '"$CLI" setup' /dev/null >"$scratch/output"
grep -Fq 'Installing Docker Compose: docker-compose-plugin=5.8.1-1' "$scratch/output"
test -f "$STATE/compose"
grep -Fxq 'verify docker/sysbox' "$CALLS"

# Do not silently add an unplanned Compose install if the plugin becomes unavailable.
fresh_fixture
existing_docker
if printf 'y\n' | env MOCK_DOCKER_PACKAGE=docker-ce MOCK_COMPOSE_LOST=yes \
    script -qefc '"$CLI" setup' /dev/null >"$scratch/output"; then exit 1; fi
grep -Fq 'Docker Compose no longer matches the approved plan' "$scratch/output"
test ! -e "$STATE/compose"
test ! -e "$HOME/.baibysitter/config.sh"
if grep -Eq 'verify docker/| install .*docker-compose' "$CALLS"; then exit 1; fi

# Debian and Ubuntu hosts can reuse registered runtimes even with existing containers.
for scenario in debian/sysbox ubuntu/runsc; do
    fresh_fixture
    distro=${scenario%/*} runtime=${scenario#*/}
    existing_docker
    if [[ $runtime == sysbox ]]; then touch "$STATE/sysbox"; else touch "$STATE/runsc"; fi
    printf 'y\n' | env MOCK_DISTRO="$distro" B9R_RUNTIME="$runtime" \
        script -qefc '"$CLI" setup' /dev/null >"$scratch/output"
    grep -Fq 'Reuse installed Docker without upgrading the engine' "$scratch/output"
    diff -u <(printf 'verify docker/%s\n' "$runtime") "$CALLS"
done

# One Debian/Ubuntu plan approval covers a missing gVisor source and the
# validated runsc version, plus registration/reload when needed.
for distro in debian ubuntu; do
    fresh_fixture
    if printf '1\n3\nn\n' | env MOCK_DISTRO="$distro" script -qefc '"$CLI" setup' /dev/null >"$scratch/output"; then exit 1; fi
    grep -Fq 'official signed APT release source' "$scratch/output"
    grep -Fq 'gVisor: Add the official APT source' "$scratch/output"
    grep -Fq 'Register runsc in local Docker and reload the service if needed.' "$scratch/output"
    unchanged

    printf '1\n3\ny\n' | env MOCK_DISTRO="$distro" MOCK_GVISOR_SOURCE_MISSING=yes MOCK_GVISOR_REGISTER=yes \
        script -qefc '"$CLI" setup' /dev/null >"$scratch/output"
    grep -Fq 'Install package: runsc=20261226.0' "$scratch/output"
    grep -Fxq 'deb [arch=amd64 signed-by=/etc/apt/keyrings/b9r-gvisor.gpg] https://storage.googleapis.com/gvisor/releases release main' "$STATE/gvisor-source"
    grep -Fxq 'sudo runsc install --clobber=false' "$CALLS"
    grep -Fxq 'sudo systemctl reload docker' "$CALLS"
    if grep -Eq 'signing key\?|Install runsc.*\?|reload the Docker service\?' "$scratch/output"; then exit 1; fi
    grep -Fxq 'sudo apt-get update' "$CALLS"
    grep -Fxq 'sudo env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l apt-get --no-remove -o Dpkg::Options::=--force-confold install -y -- runsc=20261226.0' "$CALLS"
    grep -Fxq 'verify docker/runsc' "$CALLS"
    if grep -Fq sysbox "$CALLS"; then exit 1; fi
done

# A declined plan leaves an existing distribution-packaged runtime untouched.
fresh_fixture
existing_docker
touch "$STATE/runsc"
printf '0.0~20240729.0-4+b7\n' >"$STATE/runsc-package"
if printf 'n\n' | B9R_RUNTIME=runsc script -qefc '"$CLI" setup' /dev/null >"$scratch/output"; then exit 1; fi
grep -Fq 'Install or update gVisor from its official signed APT release source' "$scratch/output"
grep -Fxq '0.0~20240729.0-4+b7' "$STATE/runsc-package"
unchanged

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

# A supplied package is staged and verified without invoking curl.
fresh_fixture
existing_docker
printf 'cached package\n' >"$scratch/sysbox.deb"
printf 'y\n' | B9R_SYSBOX_PACKAGE="$scratch/sysbox.deb" script -qefc '"$CLI" setup' /dev/null >"$scratch/output"
diff -u <(printf '%s\n' "$sysbox_install_call" 'verify docker/sysbox') \
    <(awk '{ sub("/tmp/b9r-sysbox[.][^/]+/", "/tmp/b9r-sysbox.FIXTURE/"); print }' "$CALLS")
fresh_fixture
existing_docker
if printf 'y\n' | B9R_SYSBOX_PACKAGE="$scratch/sysbox.deb" MOCK_BAD_CHECKSUM=yes script -qefc '"$CLI" setup' /dev/null >"$scratch/output"; then exit 1; fi
test ! -f "$STATE/sysbox"
test ! -s "$CALLS"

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
if printf 'y\ny\n' | MOCK_BAD_CHECKSUM=yes script -qefc '"$CLI" setup' /dev/null >"$scratch/output"; then exit 1; fi
if grep -Eq 'sysbox-ce_.*\.deb|^verify |usermod' "$CALLS" || grep -Fq 'Setup complete' "$scratch/output"; then exit 1; fi
test ! -f "$STATE/sysbox"
test ! -f "$STATE/group"
test ! -e "$HOME/.baibysitter/config.sh"

# A failed workspace check never persists defaults or announces setup success.
fresh_fixture
if printf 'y\ny\n' | MOCK_FAIL_PROBE=yes script -qefc '"$CLI" setup' /dev/null >"$scratch/output"; then exit 1; fi
test -x "$CLI"
test ! -e "$HOME/.baibysitter/config.sh"
test ! -e "$HOME/.local/bin/b9r"
test ! -e "$STATE/proxy"
grep -Fq '❌ Workspace verification failed' "$scratch/output"
if grep -Fq 'Setup complete' "$scratch/output"; then exit 1; fi

# A partially installed Sysbox binary does not make the Docker runtime usable.
fresh_fixture
existing_docker
touch "$STATE/sysbox"
if printf 'n\n' | MOCK_SYSBOX_UNREGISTERED=yes script -qefc '"$CLI" setup' /dev/null >"$scratch/output"; then exit 1; fi
grep -Fq 'Docker does not advertise sysbox-runc.' "$scratch/output"
grep -Fq 'rerun setup and select runc' "$scratch/output"
unchanged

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
