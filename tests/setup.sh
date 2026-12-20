#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
checkout="$scratch/install dir's checkout"
mkdir -p "$checkout" "$scratch/bin" "$scratch/caller"
cp -a "$root/b9r" "$root/lib" "$root/images" "$root/modules" "$root/proxies" "$root/.gitignore" "$checkout/"
export REAL_GREP
REAL_GREP=$(command -v grep)
# Exercise legacy menus independently of the distro, then the first-host path below.
cat >"$scratch/bin/grep" <<'STUB'
#!/usr/bin/env bash
if [[ $* == '-Eq ^ID=(debian|ubuntu)$ /etc/os-release' ]]; then
    [[ ${MOCK_FIRST_HOST-} == yes ]]
    exit
fi
exec "$REAL_GREP" "$@"
STUB
chmod +x "$scratch/bin/grep"
export PATH="$scratch/bin:$PATH"
export MOCK_CALLS="$scratch/docker.calls"
export MOCK_PROXY_STATE="$scratch/docker.proxy"
export MOCK_NETWORK_STATE="$scratch/docker.network"
export MOCK_NETWORK_ID=badc0ffebadc0ffebadc0ffebadc0ffebadc0ffebadc0ffebadc0ffebadc0ffe
export MOCK_ID=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
unset B9R_ENGINE B9R_RUNTIME DOCKER_HOST DOCKER_CONTEXT
cat >"$scratch/bin/docker" <<'STUB'
#!/usr/bin/env bash
set -eu
if [[ $1 == --version ]]; then printf 'docker fixture\n'; exit 0; fi
printf '%s\n' "$*" >>"$MOCK_CALLS"
case "$1" in
    network)
        case "$2" in
            ls) if [[ -f $MOCK_NETWORK_STATE ]]; then printf 'b9r-workspaces\n'; fi ;;
            inspect)
                [[ ${*: -1} == b9r-workspaces && -f $MOCK_NETWORK_STATE ]] &&
                    printf '%s b9r-workspaces local bridge %s %s %s true\n' "$MOCK_NETWORK_ID" \
                        "${MOCK_NETWORK_INTERNAL:-false}" "${MOCK_NETWORK_OWNER:-workspace}" "${MOCK_NETWORK_ICC:-true}" ;;
            create)
                [[ $* == 'network create --driver bridge --label dev.baibysitter.network=workspace --opt com.docker.network.bridge.enable_icc=true --opt com.docker.network.bridge.enable_ip_masquerade=true b9r-workspaces' ]]
                test ! -f "$MOCK_NETWORK_STATE"
                touch "$MOCK_NETWORK_STATE"
                printf '%s\n' "$MOCK_NETWORK_ID" ;;
            *) exit 99 ;;
        esac ;;
    volume)
        case "$2" in
            inspect) [[ -f $MOCK_PROXY_STATE.volume ]] && printf 'cliproxyapi\n' ;;
            create) [[ $* == *'--label dev.baibysitter.proxy=cliproxyapi b9r-proxy-llm-data' ]] &&
                touch "$MOCK_PROXY_STATE.volume" ;;
            *) exit 99 ;;
        esac ;;
    container)
        case "$2" in
            ls) : ;;
            inspect)
                [[ $4 == *'.State.Status'* && $5 == b9r-proxy-llm && -f $MOCK_PROXY_STATE ]]
                printf '%s %s %s\n' "$MOCK_ID" "$(cat "$MOCK_PROXY_STATE")" "${MOCK_PROXY_OWNER:-cliproxyapi}" ;;
            create)
                [[ $* == *'--name b9r-proxy-llm --label dev.baibysitter.proxy=cliproxyapi'* &&
                    $* == *'source=b9r-proxy-llm-data,target=/data'* && $* != *--runtime* &&
                    $* == *"--network $MOCK_NETWORK_ID "* ]]
                if [[ ${MOCK_EXPECT_PUBLISH-} == 1 ]]; then
                    [[ $* == *'--publish 0.0.0.0:8317:8317/tcp'* ]]
                else
                    [[ $* != *--publish* ]]
                fi
                printf 'created\n' >"$MOCK_PROXY_STATE"
                printf '%s\n' "$MOCK_ID" ;;
            start)
                [[ $3 == "$MOCK_ID" ]]
                if [[ ${MOCK_PROXY_CONFLICT-} == 1 ]]; then
                    printf 'port is already allocated\n' >&2
                    exit 1
                fi
                printf 'running\n' >"$MOCK_PROXY_STATE" ;;
            restart) [[ $3 == "$MOCK_ID" ]] ;;
            exec)
                [[ $(cat "$MOCK_PROXY_STATE") == running ]]
                if [[ $3 == --interactive ]]; then
                    [[ $4 == "$MOCK_ID" ]]
                    IFS= read -r MOCK_MANAGEMENT_PASSWORD
                    [[ -n $MOCK_MANAGEMENT_PASSWORD ]]
                    printf '%s\n' "$MOCK_MANAGEMENT_PASSWORD" >"$MOCK_PROXY_STATE.password"
                else
                    [[ $3 == "$MOCK_ID" && ${MOCK_PROXY_UNREADY-} != 1 ]]
                fi ;;
            logs) printf 'proxy fixture logs\n' ;;
            *) exit 99 ;;
        esac ;;
    context)
        case "$2" in
            show) printf 'default\n' ;;
            inspect)
                [[ $# == 4 && $3 == --format ]]
                printf '%s\n' "${MOCK_DOCKER_ENDPOINT:-ssh://fixture}" ;;
            *) exit 99 ;;
        esac ;;
    info)
        if [[ $* == *'.DefaultRuntime'* ]]; then
            printf 'fixture-daemon runc'
            if [[ $* == *'.Runtimes'* ]]; then printf ' runc sysbox-runc runsc'; fi
            printf '\n'
            exit 0
        fi
        case "${MOCK_DOCKER_INFO-}" in
            denied) printf 'permission denied connecting to the Docker socket\n' >&2; exit 1 ;;
            denied-zero) printf 'permission denied connecting to the Docker socket\n' >&2; exit 0 ;;
            no-runtime) printf 'server\nrunc\n' ;;
            needs-group)
                if [[ ${MOCK_SG_ACTIVE-} == 1 ]]; then
                    printf 'server\nrunc\n'
                else
                    printf 'permission denied connecting to the Docker socket\n' >&2
                    exit 1
                fi ;;
            *) printf 'server\nsysbox-runc\nrunsc\n' ;;
        esac ;;
    cp) [[ -f $2 && $3 == "$MOCK_ID:/data/config.yaml" ]] && cp -- "$2" "$MOCK_PROXY_STATE.config" ;;
    ps) printf '%s\n' "${MOCK_FORWARD_ROWS-}" ;;
    build)
        [[ $2 == --iidfile && $4 == - ]]
        cat >/dev/null
        printf 'Docker fixture build progress\n'
        [[ ${MOCK_FAIL_BUILD-} != 1 ]] || exit 47
        if [[ ${MOCK_MISSING_IMAGE-} != 1 ]]; then printf 'sha256:%s\n' "$MOCK_ID" >"$3"; fi ;;
    create) [[ $* == *"--network $MOCK_NETWORK_ID "* ]]; printf '%s\n' "$MOCK_ID" ;;
    start) [[ ${MOCK_FAIL_START-} != 1 ]] ;;
    inspect)
        if [[ $* == *dev.baibysitter.shell-user* ]]; then
            printf '%s\n' "${MOCK_SHELL_USER-}"
        else
            printf '%s sysbox-runc %s\n' "$MOCK_ID" "${MOCK_MANAGED-true}"
        fi ;;
    exec)
        case "$2" in
            --user)
                [[ $3 == 0 && $4 == "$MOCK_ID" && ${*: -4:1} == b9r-account && ${MOCK_FAIL_ACCOUNT-} != 1 ]] ;;
            --interactive)
                [[ $3 == --user && $5 == --tty && $6 == "$MOCK_ID" ]]
                if [[ $4 == root ]]; then
                    [[ $7 == /bin/bash && $8 == -i ]]
                else
                    [[ $4 == "${MOCK_SHELL_USER#*:}" && $7 == /usr/bin/env && $8 == "HOME=/home/${MOCK_SHELL_USER%%:*}" ]]
                fi ;;
            *) [[ $2 == "$MOCK_ID" && ( $3 == true || ( $3 == docker && $4 == info ) ) ]] ;;
        esac ;;
    rm) [[ $2 == --force && $3 == "$MOCK_ID" ]] ;;
    logs) : ;;
    *) exit 99 ;;
esac
STUB
chmod +x "$scratch/bin/docker"

cli="$checkout/b9r"
config="$checkout/config.sh"
ln -s "$cli" "$scratch/bin/b9r"
cd "$scratch/caller"
b9r help >help
grep -Fxq '  setup' help
b9r setup help >help
grep -q -- '--component' help
b9r setup --list >setup-items
test ! -s setup-items
test ! -e "$MOCK_CALLS"
b9r setup --status >status
for component in docker podman sysbox gvisor; do grep -q "^$component:" status; done
test ! -e "$config"
git -C "$checkout" init -q
git -C "$checkout" check-ignore config.sh

for denied in denied denied-zero; do
    if MOCK_DOCKER_INFO=$denied b9r setup --check >failure 2>&1; then exit 1; fi
    grep -Fq 'permission denied connecting to the Docker socket' failure
    grep -Fq 'docker info failed for this user' failure
    if grep -Fq 'does not advertise' failure; then exit 1; fi
done
if MOCK_DOCKER_INFO=no-runtime b9r setup --check >failure 2>&1; then exit 1; fi
grep -Fq 'Docker does not advertise sysbox-runc' failure
test ! -e "$config"

if MOCK_FAIL_START=1 b9r setup --check >failure 2>&1; then
    printf 'A failed start was reported as ready.\n' >&2
    exit 1
fi
grep -q 'workspace smoke test failed' failure
test ! -e "$config"
grep -Fxq "rm --force $MOCK_ID" "$MOCK_CALLS"
test "$(grep -c '^network create ' "$MOCK_CALLS")" = 1

# Stale forwarding rules still block workspace creation before any account is provisioned.
: >"$MOCK_CALLS"
if MOCK_FORWARD_ROWS='b9r-relay test001' b9r create debian-13 as test001 >failure 2>&1; then exit 1; fi
grep -Fq 'stale forwarding rules reference test001' failure
if grep -Eq '^(build|create|start|exec|rm) ' "$MOCK_CALLS"; then exit 1; fi

: >"$MOCK_CALLS"
if MOCK_FAIL_ACCOUNT=1 b9r create debian-13 as test001 >failure 2>&1; then exit 1; fi
grep -Fq 'could not provision workspace account' failure
grep -Fxq "rm --force $MOCK_ID" "$MOCK_CALLS"
: >"$MOCK_CALLS"
b9r create debian-13 as test001 >created 2>progress
grep -Fxq 'test001' created
grep -Fxq 'Docker fixture build progress' progress
if grep -Fq 'build progress' created; then exit 1; fi
grep -q 'create --name test001 .*--label dev.baibysitter.shell-user=.* --hostname test001 ' "$MOCK_CALLS"
grep -q "^exec --user 0 $MOCK_ID " "$MOCK_CALLS"
# Distinct UID and primary GID also check that the exec arguments aren't swapped.
MOCK_SHELL_USER=roland:1000:2000 b9r shell --name test001
grep -Fq "exec --interactive --user 1000:2000 --tty $MOCK_ID /usr/bin/env HOME=/home/roland " "$MOCK_CALLS"
: >"$MOCK_CALLS"
if MOCK_SHELL_USER= b9r shell --name test001 >failure 2>&1; then exit 1; fi
grep -Fq 'no provisioned shell account' failure
if MOCK_SHELL_USER=root:0:0 b9r shell --name test001 >failure 2>&1; then exit 1; fi
if MOCK_SHELL_USER=roland:0:1000 b9r shell --name test001 >failure 2>&1; then exit 1; fi
if MOCK_SHELL_USER=roland:1000:0 b9r shell --name test001 >failure 2>&1; then exit 1; fi
if MOCK_MANAGED=false MOCK_SHELL_USER=roland:1000:2000 b9r shell --name test001 >failure 2>&1; then exit 1; fi
grep -Fq 'not a b9r-managed environment' failure
if grep -Eq '^exec ' "$MOCK_CALLS"; then exit 1; fi
b9r shell --name test001 --as root
grep -Fxq "exec --interactive --user root --tty $MOCK_ID /bin/bash -i" "$MOCK_CALLS"
test ! -e "$config"

for override in MOCK_NETWORK_OWNER=foreign MOCK_NETWORK_INTERNAL=true MOCK_NETWORK_ICC=false; do
    : >"$MOCK_CALLS"
    if env "$override" b9r setup --check >failure 2>&1; then
        printf 'Setup accepted a conflicting workspace network.\n' >&2
        exit 1
    fi
    grep -q 'not a managed outbound workspace bridge' failure
    if grep -Eq '^(build|create|network (create|connect)|container (create|start)) ' "$MOCK_CALLS"; then exit 1; fi
    test ! -e "$config"
done

: >"$MOCK_CALLS"
b9r setup --check >setup-output 2>&1
test -f "$config"
test ! -e config.sh
grep -Eq '^create --name b9r-setup-.* --runtime sysbox-runc ' "$MOCK_CALLS"
grep -Fxq "exec $MOCK_ID docker info" "$MOCK_CALLS"
grep -Fxq "rm --force $MOCK_ID" "$MOCK_CALLS"
grep -q '^container create --name b9r-proxy-llm ' "$MOCK_CALLS"
grep -Eq "^cp /tmp/[^ ]+ $MOCK_ID:/data/config.yaml$" "$MOCK_CALLS"
grep -Fqx '  allow-remote: true' "$checkout/proxies/cliproxyapi/config-template.yaml"
grep -Fqx '  secret-key: "changeme"' "$checkout/proxies/cliproxyapi/config-template.yaml"
grep -Eq '^Generating random password for http://localhost:8317/management.html: [A-Za-z0-9]{20}$' setup-output
password=$(sed -n 's/^Generating random password for http:\/\/localhost:8317\/management.html: //p' setup-output)
grep -Fxq "  secret-key: '$password'" "$MOCK_PROXY_STATE.config"
grep -Fqx '  disable-control-panel: false' "$checkout/proxies/cliproxyapi/config-template.yaml"
grep -Fxq "container start $MOCK_ID" "$MOCK_CALLS"
test "$(grep -c '^container exec .* timeout ' "$MOCK_CALLS")" = 1
if grep -Eq '^network (create|connect) |^container create .*--publish' "$MOCK_CALLS"; then exit 1; fi

# Never mutate a same-name container that Baibysitter does not manage.
: >"$MOCK_CALLS"
if MOCK_PROXY_OWNER=foreign b9r setup --check >failure 2>&1; then exit 1; fi
grep -q 'the container name is already in use' failure
if grep -Eq '^(container (create|start|rm|exec)|network connect|volume) ' "$MOCK_CALLS"; then exit 1; fi

# The existing unpublished container is reused even if local publication would
# apply to a new one. There is no migration or extra wiring inspection.
: >"$MOCK_CALLS"
MOCK_DOCKER_ENDPOINT=unix:///var/run/docker.sock b9r setup --check >existing-output 2>&1
if grep -Eq '^(container (create|start|rm|restart)|network connect|context|volume) ' "$MOCK_CALLS"; then exit 1; fi
if grep -q '^Generating random password' existing-output; then exit 1; fi
test "$(grep -c '^container inspect ' "$MOCK_CALLS")" = 1
test "$(grep -c '^container exec .* timeout ' "$MOCK_CALLS")" = 1

# A fresh local proxy gets the binding at creation. Docker reports a port
# conflict on start; a retry starts the same container after the port is free.
rm -- "$MOCK_PROXY_STATE"
: >"$MOCK_CALLS"
if MOCK_DOCKER_ENDPOINT=unix:///var/run/docker.sock MOCK_EXPECT_PUBLISH=1 MOCK_PROXY_CONFLICT=1 \
    b9r setup --check >failure 2>&1; then exit 1; fi
grep -q '^container create .*--publish 0.0.0.0:8317:8317/tcp' "$MOCK_CALLS"
grep -q 'port is already allocated' failure
grep -q 'LLM proxy setup failed' failure
if grep -Eq '^(container (rm|exec)|volume create) ' "$MOCK_CALLS"; then exit 1; fi
: >"$MOCK_CALLS"
MOCK_DOCKER_ENDPOINT=unix:///var/run/docker.sock b9r setup --check
grep -Fxq "container start $MOCK_ID" "$MOCK_CALLS"
if grep -Eq '^(container (create|rm)|network connect|context|volume) ' "$MOCK_CALLS"; then exit 1; fi

if MOCK_PROXY_UNREADY=1 b9r setup --check >failure 2>&1; then exit 1; fi
grep -Fq 'proxy fixture logs' failure
grep -Fq 'port 8317 did not become ready' failure

(
    export B9R_ENGINE='' B9R_RUNTIME=''
    source "$config"
    test -z "$B9R_ENGINE"
    test -z "$B9R_RUNTIME"
)

cp "$config" "$scratch/generated-config"
: >"$MOCK_CALLS"
B9R_RUNTIME=gvisor b9r setup --check
grep -Eq '^create --name b9r-setup-.* --runtime runsc ' "$MOCK_CALLS"
if grep -Eq '^container (create|start) ' "$MOCK_CALLS"; then exit 1; fi
printf 'exited\n' >"$MOCK_PROXY_STATE"
: >"$MOCK_CALLS"
B9R_RUNTIME=gvisor b9r setup --check
grep -Fxq "container start $MOCK_ID" "$MOCK_CALLS"
if grep -q '^container create ' "$MOCK_CALLS"; then exit 1; fi
cmp "$config" "$scratch/generated-config"

printf '# Manual configuration\nexport B9R_ENGINE=docker\nexport B9R_RUNTIME=sysbox\n' >"$config"
cp "$config" "$scratch/custom-config"
: >"$MOCK_CALLS"
for pair in 'podman sysbox' 'podman gvisor' 'docker invalid'; do
    read -r engine runtime <<<"$pair"
    if B9R_ENGINE=$engine B9R_RUNTIME=$runtime b9r setup --check >failure 2>&1; then
        printf 'An unsupported backend passed validation.\n' >&2
        exit 1
    fi
    grep -q 'unsupported engine/runtime' failure
done
if B9R_ENGINE='' b9r setup --check >failure 2>&1 || B9R_RUNTIME='' b9r setup --check >failure 2>&1; then
    printf 'An explicitly empty environment variable was replaced by a file default.\n' >&2
    exit 1
fi
test ! -s "$MOCK_CALLS"
if MOCK_FAIL_START=1 b9r setup --check >failure 2>&1; then exit 1; fi
cmp "$config" "$scratch/custom-config"
b9r setup --check
cmp "$config" "$scratch/custom-config"

# Keep the menu tests independent of the runner's installed APT packages.
printf '#!/usr/bin/env bash\nexit 1\n' >"$scratch/bin/dpkg-query"
printf '#!/usr/bin/env bash\nprintf "runsc fixture\\n"\n' >"$scratch/bin/runsc"
chmod +x "$scratch/bin/dpkg-query" "$scratch/bin/runsc"

: >"$MOCK_CALLS"
printf 'skip\ngvisor\n\n' | script -qefc 'b9r setup' /dev/null >menu
grep -Fq 'Kept existing' menu
grep -Eq '^create --name b9r-setup-.* --runtime runsc ' "$MOCK_CALLS"
cmp "$config" "$scratch/custom-config"

rm -- "$config"
: >"$MOCK_CALLS"
printf 'invalid\nskip\ngvisor\n\n' | script -qefc 'b9r setup' /dev/null >menu
grep -Fq 'Choose one of docker/podman/skip.' menu
grep -Fq 'Runtime to install or update [sysbox/gvisor/builtin/skip] (default sysbox)' menu
grep -Eq '^create --name b9r-setup-.* --runtime runsc ' "$MOCK_CALLS"
grep -Fxq 'export B9R_RUNTIME="${B9R_RUNTIME-gvisor}"' "$config"

export PODMAN_CALLS="$scratch/podman.calls"
cat >"$scratch/bin/podman" <<'STUB'
#!/usr/bin/env bash
set -eu
printf '%s\n' "$*" >>"$PODMAN_CALLS"
case "$1" in
    container)
        case "$2" in
            inspect) [[ -f $PODMAN_CALLS.proxy ]]; printf '%s running cliproxyapi\n' "$MOCK_ID" ;;
            ls) : ;;
            create)
                [[ $* == *'--name b9r-proxy-llm '* && $* != *--publish* && $* != *--network* ]]
                printf '%s\n' "$MOCK_ID" ;;
            cp) [[ -f $3 && $4 == "$MOCK_ID:/data/config.yaml" ]] ;;
            start) [[ $3 == "$MOCK_ID" ]]; touch "$PODMAN_CALLS.proxy" ;;
            restart) [[ $3 == "$MOCK_ID" ]] ;;
            exec)
                if [[ $3 == --interactive ]]; then
                    [[ $4 == "$MOCK_ID" ]]
                    grep -Fxq 'short'
                else
                    [[ $3 == "$MOCK_ID" ]]
                fi ;;
            *) exit 99 ;;
        esac ;;
    volume)
        case "$2" in
            inspect) [[ -f $PODMAN_CALLS.volume ]]; printf 'cliproxyapi\n' ;;
            create) touch "$PODMAN_CALLS.volume" ;;
            *) exit 99 ;;
        esac ;;
    cp) [[ -f $2 && $3 == "$MOCK_ID:/data/config.yaml" ]] ;;
    --version) printf 'podman fixture\n' ;;
    info|start|logs) : ;;
    build)
        [[ $2 == --iidfile && $* == *debian-13-builtin/Dockerfile* ]]
        printf 'Podman fixture build progress\n'
        [[ ${MOCK_FAIL_BUILD-} != 1 ]] || exit 47
        if [[ ${MOCK_MISSING_IMAGE-} != 1 ]]; then printf '%s\n' "$MOCK_ID" >"$3"; fi ;;
    create) [[ $* == *dev.baibysitter.runtime=builtin* && $* != *--runtime* ]]; printf '%s\n' "$MOCK_ID" ;;
    exec) [[ $* == *"$MOCK_ID true" || $* == "exec --user 0 $MOCK_ID "* ]] ;;
    ps) [[ $* == *dev.baibysitter.managed=true* ]]; printf 'plain-workspace\n' ;;
    inspect) printf '%s builtin %s\n' "$MOCK_ID" "${MOCK_MANAGED-true}" ;;
    rm) [[ $2 == --force && $3 == "$MOCK_ID" ]] ;;
    *) exit 99 ;;
esac
STUB
chmod +x "$scratch/bin/podman"

# Both adapters expose build output on stderr and preserve the engine's failure.
(
    cd "$checkout"
    for engine in docker podman; do
        source "lib/engines/$engine.sh"
        image=$(engine_build_image images/debian-13-builtin/Dockerfile 2>"$scratch/progress")
        case $engine in
            docker) [[ $image == "sha256:$MOCK_ID" ]]; grep -Fxq 'Docker fixture build progress' "$scratch/progress" ;;
            podman) [[ $image == "$MOCK_ID" ]]; grep -Fxq 'Podman fixture build progress' "$scratch/progress" ;;
        esac
        status=0
        MOCK_FAIL_BUILD=1 engine_build_image images/debian-13-builtin/Dockerfile >"$scratch/image" 2>"$scratch/progress" || status=$?
        [[ $status == 47 && ! -s $scratch/image ]]
        grep -Fq 'fixture build progress' "$scratch/progress"
        status=0
        MOCK_MISSING_IMAGE=1 engine_build_image images/debian-13-builtin/Dockerfile >"$scratch/image" 2>"$scratch/progress" || status=$?
        [[ $status == 1 && ! -s $scratch/image ]]
        grep -Fq 'did not return an image ID' "$scratch/progress"
    done
)
for helper in newuidmap newgidmap getsubids; do
    printf '#!/usr/bin/env bash\nprintf "0: fixture 100000 65536\\n"\n' >"$scratch/bin/$helper"
    chmod +x "$scratch/bin/$helper"
done

# Switch from the generated Docker/gVisor config and remember both choices.
: >"$MOCK_CALLS"
printf 'podman\n\nshort\ny\n' | script -qefc 'b9r setup' /dev/null >menu || { cat menu; exit 1; }
grep -Fq 'Podman support is experimental.' menu
grep -Fq 'Runtime to install or update [builtin/skip] (default builtin)' menu
grep -Fxq 'export B9R_ENGINE="${B9R_ENGINE-podman}"' "$config"
grep -Fxq 'export B9R_RUNTIME="${B9R_RUNTIME-builtin}"' "$config"
test ! -s "$MOCK_CALLS"
grep -Fxq "exec $MOCK_ID true" "$PODMAN_CALLS"
grep -q '^container create --name b9r-proxy-llm ' "$PODMAN_CALLS"

printf '\n\nshort\nshort\n' | script -qefc 'b9r setup' /dev/null >menu
grep -Fq 'Engine to install or update [docker/podman/skip] (default podman)' menu
grep -Fq 'Runtime to install or update [builtin/skip] (default builtin)' menu
b9r list | grep -Fxq plain-workspace
: >"$PODMAN_CALLS"
if MOCK_MANAGED=false b9r rm --name plain-workspace >failure 2>&1; then exit 1; fi
if grep -q '^rm ' "$PODMAN_CALLS"; then exit 1; fi
b9r rm --name plain-workspace | grep -Fxq plain-workspace
test ! -s "$MOCK_CALLS"

B9R_ENGINE=docker B9R_RUNTIME=builtin b9r setup --check
grep -Eq '^create --name b9r-setup-.* --label dev.baibysitter.runtime=builtin ' "$MOCK_CALLS"
grep -Fxq "exec $MOCK_ID true" "$MOCK_CALLS"
grep -Fxq 'export B9R_ENGINE="${B9R_ENGINE-podman}"' "$config"

# Exercise Docker group approval and the actual sh quoting used by sg.
unset DOCKER_HOST DOCKER_CONTEXT
export MOCK_GROUP_CHANGE="$scratch/group-change"
for helper in id stat sudo sg; do
    cat >"$scratch/bin/$helper" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
case "${0##*/}" in
    stat)
        [[ "${*: -1}" == /var/run/docker.sock ]]
        printf 'socket 0 docker 987 srw-rw----\n' ;;
    id)
        case "$*" in
            -G) printf '1000\n' ;;
            -un) printf 'fixture-user\n' ;;
            '-G fixture-user')
                if [[ -f $MOCK_GROUP_CHANGE ]]; then printf '1000 987\n'; else printf '1000\n'; fi ;;
            *) exit 99 ;;
        esac ;;
    sudo)
        [[ $* == '-- usermod -aG docker -- fixture-user' ]]
        printf '%s\n' "$*" >>"$MOCK_GROUP_CHANGE" ;;
    sg)
        [[ $1 == docker && $2 == -c && -f $MOCK_GROUP_CHANGE ]]
        export MOCK_SG_ACTIVE=1
        exec /bin/sh -c "$3" ;;
esac
STUB
    chmod +x "$scratch/bin/$helper"
done

if printf 'docker\nn\n' | MOCK_DOCKER_INFO=needs-group script -qefc 'b9r setup' /dev/null >menu; then exit 1; fi
grep -Fq 'This grants root-level access to Docker. [y/N]' menu
test ! -e "$MOCK_GROUP_CHANGE"

printf 'docker\ny\nbuiltin\ny\n' | MOCK_DOCKER_INFO=needs-group script -qefc 'b9r setup' /dev/null >menu || { cat menu; exit 1; }
grep -Fxq -- '-- usermod -aG docker -- fixture-user' "$MOCK_GROUP_CHANGE"
grep -Fq 'Workspace smoke test passed for docker + builtin' menu
grep -Fxq 'export B9R_ENGINE="${B9R_ENGINE-docker}"' "$config"

printf 'skip\nbuiltin\n\n' | MOCK_DOCKER_INFO=needs-group script -qefc 'b9r setup' /dev/null >menu
grep -Fq 'Workspace smoke test passed for docker + builtin' menu
test "$(wc -l <"$MOCK_GROUP_CHANGE")" -eq 1

# Empty input on a fresh interactive setup generates and prints a random password.
rm -- "$MOCK_PROXY_STATE" "$MOCK_PROXY_STATE.volume"
printf 'skip\nbuiltin\n\n' | script -qefc 'b9r setup' /dev/null >menu || { cat menu; exit 1; }
grep -Fq 'Management password for http://localhost:8317/management.html' menu
grep -Eq 'Generating random password for http://localhost:8317/management.html: [A-Za-z0-9]{20}' menu
password=$(sed -n 's/^.*Generating random password for http:\/\/localhost:8317\/management.html: //p' menu | tr -d '\r')
grep -Fxq "  secret-key: '$password'" "$MOCK_PROXY_STATE.config"

# A fresh interactive proxy accepts a management password without putting it in engine args.
rm -- "$MOCK_PROXY_STATE" "$MOCK_PROXY_STATE.volume"
: >"$MOCK_CALLS"
printf 'skip\nbuiltin\nshort\n' |
    MOCK_DOCKER_INFO=needs-group script -qefc 'b9r setup' /dev/null >menu || { cat menu; exit 1; }
grep -Fq 'Management password for http://localhost:8317/management.html' menu
grep -Fq 'Management dashboard enabled' menu
test "$(grep -c '^container exec .* timeout ' "$MOCK_CALLS")" = 1
grep -Fxq "  secret-key: 'short'" "$MOCK_PROXY_STATE.config"
grep -Fxq "  secret-key: 'short'" "$MOCK_PROXY_STATE.config"
if grep -Fxq 'short' "$MOCK_CALLS"; then
    printf 'Management password leaked into Docker command arguments.\n' >&2
    exit 1
fi
if grep -q '^container restart ' "$MOCK_CALLS"; then exit 1; fi

# First-host setup uses the same real workspace/proxy/config path, not --check
# recursion. No runtime or engine package is needed for an existing backend.
(
    export HOME="$scratch/first host" SHELL=/bin/bash MOCK_FIRST_HOST=yes
    mkdir -p "$HOME/.baibysitter"
    cp -a "$root/b9r" "$root/lib" "$root/images" "$root/modules" "$root/proxies" "$HOME/.baibysitter/"
    printf 'y\n' | script -qefc '"$HOME/.baibysitter/b9r" setup' /dev/null >first-host
    grep -Fq 'Baibysitter | Debian / Ubuntu install plan' first-host
    grep -Fq 'APT packages: none' first-host
    grep -Fq 'Workspace smoke test passed for docker + sysbox' first-host
    grep -Fq 'Setup complete' first-host
    test "$(readlink "$HOME/.local/bin/b9r")" = "$HOME/.baibysitter/b9r"
    grep -Fxq 'export B9R_RUNTIME="${B9R_RUNTIME-sysbox}"' "$HOME/.baibysitter/config.sh"
)
