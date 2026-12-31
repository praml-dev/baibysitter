#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
checkout="$scratch/install dir's checkout"
mkdir -p "$checkout" "$scratch/bin" "$scratch/caller"
cp -a "$root/b9r" "$root/lib" "$root/images" "$root/modules" "$root/proxies" "$root/hooks" "$root/.gitignore" "$checkout/"
# This suite isolates workspace setup behavior; proxy lifecycle has its own fixture.
cat >"$checkout/proxies/squid/proxy.sh" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
chmod +x "$checkout/proxies/squid/proxy.sh"
cat >"$checkout/proxies/git/build.sh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
[[ $B9R_HOOK_PHASE == setup-pre-probe ]]
printf 'git-proxy build\n' >>"$MOCK_CALLS"
STUB
cat >"$checkout/modules/llm-proxy" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
source "$B9R_ROOT/lib/config.sh"
b9r_load_config "$B9R_ROOT/config.sh"
printf 'llm-proxy %s\n' "$*" >>"$MOCK_CALLS"
STUB
chmod +x "$checkout/modules/llm-proxy"
test "$("$checkout/b9r" setup --complete 1 '')" = $'--status\n--check\n--component'
test "$("$checkout/b9r" setup --complete 2 --component '')" = $'docker\nsysbox\ngvisor\ncompose'
test -z "$("$checkout/b9r" setup --complete 2 --status '')"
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
export MOCK_CALLS="$scratch/docker.calls" MOCK_RECIPE="$scratch/recipe" MOCK_WORKSPACE_ENV="$checkout/images/workspace.env"
export MOCK_NETWORK_STATE="$scratch/docker.network"
export MOCK_NETWORK_ID=badc0ffebadc0ffebadc0ffebadc0ffebadc0ffebadc0ffebadc0ffebadc0ffe
export MOCK_ID=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
unset B9R_ENGINE B9R_RUNTIME DOCKER_HOST DOCKER_CONTEXT
cat >"$scratch/bin/docker" <<'STUB'
#!/usr/bin/env bash
set -eu
if [[ $1 == --version ]]; then printf 'docker fixture\n'; exit 0; fi
if [[ $* == "compose version --short" ]]; then printf '2.40.3\n'; exit 0; fi
if [[ $1 == compose && $* == *' up --detach --no-deps --no-build --force-recreate workspace' ]]; then
    [[ -f $MOCK_WORKSPACE_ENV ]]
    printf 'workspace %s %s %s %s\n' "$B9R_WS_NAME" "$B9R_WS_RUNTIME" "$B9R_WS_USER" "$B9R_WS_NAME" >>"$MOCK_CALLS"
    [[ ${MOCK_FAIL_START-} != 1 ]]
    exit
fi
printf '%s\n' "$*" >>"$MOCK_CALLS"
case "$1" in
    network)
        case "$2" in
            ls) if [[ -f $MOCK_NETWORK_STATE ]]; then printf 'b9r-workspaces\n'; fi ;;
            inspect)
                [[ ${*: -1} == b9r-workspaces && -f $MOCK_NETWORK_STATE ]] &&
                    printf '%s b9r-workspaces local bridge %s false %s %s false isolated\n' "$MOCK_NETWORK_ID" \
                        "${MOCK_NETWORK_INTERNAL:-true}" "${MOCK_NETWORK_OWNER:-workspace}" "${MOCK_NETWORK_ICC:-true}" ;;
            create)
                [[ $* == 'network create --driver bridge --label dev.baibysitter.network=workspace --internal --ipv6=false --opt com.docker.network.bridge.enable_icc=true --opt com.docker.network.bridge.enable_ip_masquerade=false --opt com.docker.network.bridge.gateway_mode_ipv4=isolated b9r-workspaces' ]]
                test ! -f "$MOCK_NETWORK_STATE"
                touch "$MOCK_NETWORK_STATE"
                printf '%s\n' "$MOCK_NETWORK_ID" ;;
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
            *) printf 'server\nrunc\nsysbox-runc\nrunsc\n' ;;
        esac ;;
    ps) printf '%s\n' "${MOCK_FORWARD_ROWS-}" ;;
    build)
        [[ $2 == --iidfile && $4 == --file && ${*: -1} == "${5%/*/*}" ]]
        cp -- "$5" "$MOCK_RECIPE"
        printf 'Docker fixture build progress\n'
        [[ ${MOCK_FAIL_BUILD-} != 1 ]] || exit 47
        if [[ ${MOCK_MISSING_IMAGE-} != 1 ]]; then printf 'sha256:%s\n' "$MOCK_ID" >"$3"; fi ;;
    create)
        [[ $* == *"--network $MOCK_NETWORK_ID "* ]]
        found_env=false
        for ((i=1; i<$#; i++)); do
            if [[ ${!i} == --env-file ]]; then
                next=$((i + 1))
                [[ ${!next} == "$MOCK_WORKSPACE_ENV" && -f ${!next} ]]
                found_env=true
            fi
        done
        [[ $found_env == true ]]
        printf '%s\n' "$MOCK_ID" ;;
    start) [[ ${MOCK_FAIL_START-} != 1 ]] ;;
    inspect)
        if [[ $5 == '{{.Id}}' ]]; then printf '%s\n' "$MOCK_ID"; exit 0; fi
        printf '%s sysbox-runc %s\n' "$MOCK_ID" "${MOCK_MANAGED-true}"
        if [[ $* == *dev.baibysitter.shell-user* ]]; then printf '%s\n' "${MOCK_SHELL_USER-}"; fi ;;
    exec)
        case "$2" in
            --user)
                [[ $3 == 0 && $4 == "$MOCK_ID" ]]
                if [[ $5 == /usr/local/bin/b9r-workspace-helper && $6 == status ]]; then
                    case "${MOCK_DIND:-ready}" in
                        ready) printf 'ready\n' ;;
                        unavailable) printf 'b9r-workspace-helper: fixture dockerd timeout\n' >&2; printf 'unavailable\n' ;;
                        transport) exit 125 ;;
                        *) exit 99 ;;
                    esac
                else
                    [[ $5 == /usr/local/bin/b9r-provision-user && $# == 8 && ${MOCK_FAIL_ACCOUNT-} != 1 ]]
                fi ;;
            --interactive)
                [[ $3 == --user && $5 == --tty && $6 == "$MOCK_ID" ]]
                if [[ $4 == root ]]; then
                    [[ $7 == /bin/bash && $8 == -i ]]
                else
                    [[ $4 == 0 && $7 == /usr/local/bin/b9r-workspace-helper && $8 == shell ]]
                fi ;;
            *) [[ $2 == "$MOCK_ID" && $3 == /bin/true ]] ;;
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
for component in docker sysbox gvisor compose; do grep -q "^$component:" status; done
if grep -Eq '✅|⚠️|❌' status; then exit 1; fi
test ! -e "$config"
git -C "$checkout" init -q
git -C "$checkout" check-ignore config.sh

printf 'missing\n' >"$checkout/images/default"
if b9r setup --check >failure 2>&1; then exit 1; fi
grep -Fq 'default must name one canonical image ID' failure
test ! -e "$MOCK_CALLS"
printf 'debian-13\n' >"$checkout/images/default"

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
test "$(grep -c '^network create ' "$MOCK_CALLS")" = 1

: >"$MOCK_CALLS"
MOCK_FORWARD_ROWS='legacy-relay test001' b9r create debian-13 as test001 >output 2>success
grep -Fxq 'test001' output
if grep -Fq 'stale forwarding rules reference' success; then exit 1; fi

: >"$MOCK_CALLS"
if MOCK_FAIL_ACCOUNT=1 b9r create debian-13 as test001 >failure 2>&1; then exit 1; fi
grep -Fq 'could not provision workspace account' failure
grep -Fxq "rm --force $MOCK_ID" "$MOCK_CALLS"
if grep -Fq 'b9r-workspace-helper status' "$MOCK_CALLS"; then exit 1; fi

# Required DinD failure removes only the newly created workspace.
for runtime in sysbox runsc; do
    : >"$MOCK_CALLS"
    status=0
    MOCK_DIND=unavailable B9R_RUNTIME=$runtime b9r create debian-13 as test001 >output 2>failure || status=$?
    test "$status" = 1
    test ! -s output
    grep -Fq 'fixture dockerd timeout' failure
    grep -Fq 'this runtime requires Docker-in-Docker' failure
    grep -Fxq "rm --force $MOCK_ID" "$MOCK_CALLS"
    : >"$MOCK_CALLS"
    B9R_RUNTIME=$runtime b9r create debian-13 as test001 >output 2>success
    grep -Fxq test001 output
    grep -Fq 'Docker-in-Docker is ready' success
    if grep -q '^rm ' "$MOCK_CALLS"; then exit 1; fi
done

# Builtin tolerates a reported daemon failure, not a broken guest exec or account.
: >"$MOCK_CALLS"
MOCK_DIND=unavailable B9R_RUNTIME=runc b9r create debian-13 as test001 >output 2>failure
grep -Fxq test001 output
grep -Fq 'Docker unavailable in this workspace' failure
if grep -q '^rm ' "$MOCK_CALLS"; then exit 1; fi

for mode in transport account; do
    : >"$MOCK_CALLS"
    status=0
    if [[ $mode == transport ]]; then
        MOCK_DIND=transport B9R_RUNTIME=runc b9r create debian-13 as test001 >output 2>failure || status=$?
        grep -Fq 'could not verify the guest Docker startup result' failure
    else
        MOCK_FAIL_ACCOUNT=1 B9R_RUNTIME=runc b9r create debian-13 as test001 >output 2>failure || status=$?
        grep -Fq 'could not provision workspace account' failure
        if grep -Fq 'b9r-workspace-helper status' "$MOCK_CALLS"; then exit 1; fi
    fi
    test "$status" = 1
    test ! -s output
    if grep -Fq 'Docker unavailable' failure; then exit 1; fi
    grep -Fxq "rm --force $MOCK_ID" "$MOCK_CALLS"
done
: >"$MOCK_CALLS"
b9r create debian-13 as test001 >created 2>progress
grep -Fxq 'test001' created
grep -Fxq 'Docker fixture build progress' progress
if grep -Fq 'build progress' created; then exit 1; fi
grep -Eq '^workspace test001 sysbox-runc [^ ]+ test001$' "$MOCK_CALLS"
grep -q "^exec --user 0 $MOCK_ID " "$MOCK_CALLS"
# Distinct UID and primary GID also check that the exec arguments aren't swapped.
MOCK_SHELL_USER=roland:1000:2000 b9r shell --name test001
grep -Fxq "exec --interactive --user 0 --tty $MOCK_ID /usr/local/bin/b9r-workspace-helper shell roland 1000 2000" "$MOCK_CALLS"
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

for override in MOCK_NETWORK_OWNER=foreign MOCK_NETWORK_INTERNAL=false MOCK_NETWORK_ICC=false; do
    : >"$MOCK_CALLS"
    if env "$override" b9r setup --check >failure 2>&1; then
        printf 'Setup accepted a conflicting workspace network.\n' >&2
        exit 1
    fi
    grep -Fq 'Docker network "b9r-workspaces" does not match the required bridge configuration.' failure
    if grep -Eq '^(build|create|network (create|connect)|container (create|start)) ' "$MOCK_CALLS"; then exit 1; fi
    test ! -e "$config"
done

: >"$MOCK_CALLS"
b9r setup --check >setup-output 2>&1
! grep -Fxq 'git-proxy build' "$MOCK_CALLS"
test -f "$config"
test ! -e config.sh
grep -Eq '^workspace b9r-setup-.* sysbox-runc  ' "$MOCK_CALLS"
grep -Fxq "exec $MOCK_ID /bin/true" "$MOCK_CALLS"
grep -Fxq "exec --user 0 $MOCK_ID /usr/local/bin/b9r-workspace-helper status" "$MOCK_CALLS"
grep -Fxq "rm --force $MOCK_ID" "$MOCK_CALLS"
if grep -Fq 'Optional LLM proxy: run b9r llm-proxy setup separately.' setup-output; then exit 1; fi
if grep -Fq 'llm-proxy setup' "$MOCK_CALLS"; then exit 1; fi
if grep -Eq '^(container|volume|pull|cp) |cliproxyapi' "$MOCK_CALLS"; then exit 1; fi

(
    export B9R_ENGINE='' B9R_RUNTIME=''
    source "$config"
    test -z "$B9R_ENGINE"
    test -z "$B9R_RUNTIME"
)

cp "$config" "$scratch/generated-config"
: >"$MOCK_CALLS"
B9R_RUNTIME=runsc b9r setup --check
grep -Eq '^workspace b9r-setup-.* runsc  ' "$MOCK_CALLS"
if grep -Eq '^(container|volume|pull|cp) |cliproxyapi' "$MOCK_CALLS"; then exit 1; fi
cmp "$config" "$scratch/generated-config"

printf '# Manual configuration\nexport B9R_ENGINE=docker\nexport B9R_RUNTIME=sysbox\n' >"$config"
cp "$config" "$scratch/custom-config"
: >"$MOCK_CALLS"
for pair in 'podman runc' 'podman sysbox' 'podman runsc' 'docker invalid'; do
    read -r engine runtime <<<"$pair"
    if B9R_ENGINE=$engine B9R_RUNTIME=$runtime b9r setup --check >failure 2>&1; then
        printf 'An unsupported backend passed validation.\n' >&2
        exit 1
    fi
    grep -q 'unsupported engine' failure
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
cat >"$scratch/bin/dpkg-query" <<'STUB'
#!/usr/bin/env bash
case "${*: -1}" in
    git|curl|ca-certificates|gnupg|login|passwd|python3-yaml) printf 'installed 1.0\n' ;;
    *) exit 1 ;;
esac
STUB
printf '#!/usr/bin/env bash\nprintf "runsc fixture\\n"\n' >"$scratch/bin/runsc"
printf '#!/usr/bin/env bash\nexit 99\n' >"$scratch/bin/sudo"
chmod +x "$scratch/bin/dpkg-query" "$scratch/bin/runsc" "$scratch/bin/sudo"

: >"$MOCK_CALLS"
printf 'skip\nrunsc\n\n' | script -qefc 'b9r setup' /dev/null >menu
grep -Fq 'Kept existing' menu
test "$(grep -Em1 '^(git-proxy build|build --iidfile)' "$MOCK_CALLS")" = 'git-proxy build'
test "$(grep -Fxc 'git-proxy build' "$MOCK_CALLS")" = 1
grep -Eq '^workspace b9r-setup-.* runsc  ' "$MOCK_CALLS"
cmp "$config" "$scratch/custom-config"

rm -- "$config"
: >"$MOCK_CALLS"
printf 'invalid\nskip\nrunsc\n\n' | script -qefc 'b9r setup' /dev/null >menu
grep -Fq 'Choose one of docker/skip.' menu
grep -Fq 'Installed software (Docker runtime registration is checked separately)' menu
grep -Fq 'runsc   gVisor;' menu
grep -Fq 'runc    Standard Docker runtime;' menu
grep -Fq 'Runtime to install or update [sysbox/runsc/runc/skip] (default sysbox)' menu
grep -Eq '^workspace b9r-setup-.* runsc  ' "$MOCK_CALLS"
grep -Fxq 'export B9R_RUNTIME="${B9R_RUNTIME-runsc}"' "$config"

# Docker exposes build output on stderr and preserve the engine's failure.
(
    cd "$checkout"
    for engine in docker; do
        source "lib/engines/$engine.sh"
        image=$(engine_build_image images/debian-13/Dockerfile 2>"$scratch/progress")
        case $engine in
            docker) [[ $image == "sha256:$MOCK_ID" ]]; grep -Fxq 'Docker fixture build progress' "$scratch/progress" ;;
        esac
        status=0
        MOCK_FAIL_BUILD=1 engine_build_image images/debian-13/Dockerfile >"$scratch/image" 2>"$scratch/progress" || status=$?
        [[ $status == 47 && ! -s $scratch/image ]]
        grep -Fq 'fixture build progress' "$scratch/progress"
        status=0
        MOCK_MISSING_IMAGE=1 engine_build_image images/debian-13/Dockerfile >"$scratch/image" 2>"$scratch/progress" || status=$?
        [[ $status == 1 && ! -s $scratch/image ]]
        grep -Fq 'did not return an image ID' "$scratch/progress"
    done

    engine_build_with_progress() {
        [[ $# == 5 && $1 == --file && $2 == images/debian-13/Dockerfile &&
            $3 == --label && $4 == 'ci=$(false)' && $5 == images ]]
    }
    B9R_CREATE_ARGS=$'\t--label\nci=$(false)' engine_build_catalog_image images/debian-13/Dockerfile
)
# Paused engine is rejected before contacting either backend.
: >"$MOCK_CALLS"
for args in 'setup --check' 'create debian-13 as rejected' 'llm-proxy setup' 'setup --component podman'; do
    if B9R_ENGINE=podman b9r $args >failure 2>&1; then exit 1; fi
    grep -Fq 'support is paused' failure
done
test ! -s "$MOCK_CALLS"

MOCK_DIND=unavailable B9R_ENGINE=docker B9R_RUNTIME=runc b9r setup --check >output 2>failure
grep -Fq 'Workspace smoke test passed' output
grep -Fq 'Workspace command check passed' failure
grep -Fq 'Docker unavailable in this workspace' failure
grep -Eq '^workspace b9r-setup-.* runc  ' "$MOCK_CALLS"
grep -Fxq "exec $MOCK_ID /bin/true" "$MOCK_CALLS"
grep -Fxq "rm --force $MOCK_ID" "$MOCK_CALLS"
grep -Fxq 'export B9R_ENGINE="${B9R_ENGINE-docker}"' "$config"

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

mkdir "$checkout/images/group-fixture"
printf 'FROM scratch\n' >"$checkout/images/group-fixture/Dockerfile"
printf 'group-fixture\n' >"$checkout/images/default"
printf 'docker\ny\nrunc\ny\n' | MOCK_DOCKER_INFO=needs-group script -qefc 'b9r setup' /dev/null >menu || { cat menu; exit 1; }
cmp "$checkout/images/group-fixture/Dockerfile" "$MOCK_RECIPE"
printf 'debian-13\n' >"$checkout/images/default"
grep -Fxq -- '-- usermod -aG docker -- fixture-user' "$MOCK_GROUP_CHANGE"
grep -Fq 'Workspace smoke test passed for docker + runc' menu
grep -Fxq 'export B9R_ENGINE="${B9R_ENGINE-docker}"' "$config"

printf 'skip\nrunc\n\n' | MOCK_DOCKER_INFO=needs-group script -qefc 'b9r setup' /dev/null >menu
grep -Fq 'Workspace smoke test passed for docker + runc' menu
test "$(wc -l <"$MOCK_GROUP_CHANGE")" -eq 1

# Interactive setup runs shipped and local hooks in order with the selected
# backend and the same Docker group access as its smoke test.
cat >"$checkout/hooks/setup/05-local" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
[[ $# == 0 && $B9R_ENGINE == docker && $B9R_RUNTIME == runc && $MOCK_SG_ACTIVE == 1 ]]
[[ -f $B9R_ROOT/config.sh ]]
printf 'setup hook before\n' >>"$MOCK_CALLS"
[[ ${MOCK_HOOK_FAILURE-} != yes ]]
STUB
cat >"$checkout/hooks/setup/20-local" <<'STUB'
#!/usr/bin/env bash
printf 'setup hook after\n' >>"$MOCK_CALLS"
STUB
chmod +x "$checkout/hooks/setup/05-local" "$checkout/hooks/setup/20-local"
: >"$MOCK_CALLS"
printf 'skip\nrunc\n' | MOCK_DOCKER_INFO=needs-group script -qefc 'b9r setup' /dev/null >menu
grep -Fq 'Setting up the LLM proxy...' menu
grep -Fq 'Setup complete.' menu
diff -u <(printf '%s\n' 'setup hook before' 'llm-proxy setup' 'setup hook after') \
    <(grep -E '^(setup hook |llm-proxy setup$)' "$MOCK_CALLS")
if grep -Eqi 'management password|management dashboard' menu ||
    grep -Eq '^(container|volume|pull|cp) |cliproxyapi' "$MOCK_CALLS"; then exit 1; fi

# A failing setup hook stops the sequence and prevents the success message.
: >"$MOCK_CALLS"
if printf 'skip\nrunc\n' | MOCK_DOCKER_INFO=needs-group MOCK_HOOK_FAILURE=yes \
    script -qefc 'b9r setup' /dev/null >menu; then exit 1; fi
grep -Fq 'setup hook 05-local failed' menu
if grep -Fq 'Setup complete.' menu || grep -Eq '^(llm-proxy setup|setup hook after)$' "$MOCK_CALLS"; then exit 1; fi

# First-host setup uses the same workspace/config path, not --check
# recursion. No runtime or engine package is needed for an existing backend.
(
    export HOME="$scratch/first host" SHELL=/bin/bash MOCK_FIRST_HOST=yes
    mkdir -p "$HOME/.baibysitter"
    cp -a "$root/b9r" "$root/lib" "$root/images" "$root/modules" "$root/proxies" "$root/hooks" "$HOME/.baibysitter/"
    export MOCK_WORKSPACE_ENV="$HOME/.baibysitter/images/workspace.env"
    printf '#!/usr/bin/env bash\nexit 0\n' >"$HOME/.baibysitter/proxies/squid/proxy.sh"
    chmod +x "$HOME/.baibysitter/proxies/squid/proxy.sh"
    printf 'exit 0\n' >"$HOME/.baibysitter/proxies/git/build.sh"
    cat >"$HOME/.baibysitter/modules/llm-proxy" <<'STUB'
#!/usr/bin/env bash
printf 'llm-proxy %s\n' "$*" >>"$MOCK_CALLS"
STUB
    chmod +x "$HOME/.baibysitter/modules/llm-proxy"
    printf 'y\n' | script -qefc '"$HOME/.baibysitter/b9r" setup' /dev/null >first-host
    grep -Fq 'Baibysitter | Debian / Ubuntu install plan' first-host
    grep -Fq 'APT packages: none' first-host
    grep -Fq 'Workspace smoke test passed for docker + sysbox' first-host
    grep -Fq 'Setup complete' first-host
    if grep -Fqi 'management password' first-host; then exit 1; fi
    test "$(readlink "$HOME/.local/bin/b9r")" = "$HOME/.baibysitter/b9r"
    grep -Fxq 'export B9R_RUNTIME="${B9R_RUNTIME-sysbox}"' "$HOME/.baibysitter/config.sh"
)
