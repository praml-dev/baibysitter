#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
trap 'printf "LLM proxy fixture failed on line %s\n" "$LINENO" >&2' ERR
export STATE="$scratch/state" CALLS="$scratch/calls" PATH="$scratch/bin:$PATH"
export PROXY_LOCK_DIR="$scratch/proxies/cliproxyapi"
export ID=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
export B9R_ENGINE=docker
unset DOCKER_HOST DOCKER_CONTEXT
mkdir -p "$scratch/bin" "$STATE"
cp -a "$root/b9r" "$root/lib" "$root/modules" "$root/proxies" "$root/hooks" "$scratch/"
cli="$scratch/b9r"
test "$("$scratch/modules/llm-proxy" --complete 1 '')" = $'setup\nstatus\npublish\nunpublish\nexec\nmanagement'
test "$("$scratch/modules/llm-proxy" --complete 2 management '')" = enable
test "$("$scratch/modules/llm-proxy" --complete 2 setup '')" = --publish
test "$("$scratch/modules/llm-proxy" --complete 3 setup --publish '')" = none
test -z "$("$scratch/modules/llm-proxy" --complete 3 exec -- '')"
test ! -s "$CALLS"

cat >"$scratch/bin/docker" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "${0##*/}: $*" >>"$CALLS"
for fd in /proc/$$/fd/*; do
    if [[ $fd -ef $PROXY_LOCK_DIR ]]; then
        printf 'engine inherited the proxy operation lock\n' >&2
        exit 97
    fi
done
if [[ $1 == --host ]]; then
    [[ $2 == unix:///var/run/docker.sock && ! ${DOCKER_CONTEXT+x} && ! ${DOCKER_HOST+x} ]]
    shift 2
fi
case "$1/$2" in
    context/inspect) printf '%s\n' "${ENDPOINT:-unix:///var/run/docker.sock}" ;;
    network/inspect)
        if [[ $4 == *'{{if and'* ]]; then printf '%s\n' "$ID"
        else printf '%s b9r-workspaces local bridge false workspace true true\n' "$ID"; fi ;;
    volume/inspect) [[ -d $STATE/data ]]; printf '%s\n' "${VOLUME_OWNER:-cliproxyapi}" ;;
    volume/ls) if [[ -d $STATE/data ]]; then printf 'b9r-proxy-llm-data\n'; fi ;;
    volume/create) mkdir "$STATE/data" ;;
    image/inspect) [[ ${NO_TARGET_IMAGE:-0} != 1 ]]; printf 'sha256:%s\n' "$ID" ;;
    container/ls)
        if [[ ${DENIED:-0} == 1 ]]; then echo 'fixture daemon denied' >&2; exit 42; fi
        if [[ $* == *'label=dev.baibysitter.managed=true'* ]]; then
            if [[ -n ${WORKSPACE_NAME-} ]]; then printf '%s\n' "$WORKSPACE_NAME"; fi
        else
            if [[ -e $STATE/container ]]; then printf 'b9r-proxy-llm\n'; fi
            if [[ -n ${STALE_NAME-} ]]; then printf '%s\n' "$STALE_NAME"; fi
        fi ;;
    container/inspect)
        [[ -e $STATE/container ]]
        case "$4" in
            *'dev.baibysitter.shell-user'*)
                printf '%s /%s builtin true true fixture:1000:1000 %s\n' "$WORKSPACE_ID" "$WORKSPACE_NAME" "$ID" ;;
            *'.State.Status'*) [[ $5 == b9r-proxy-llm && ${BAD_INSPECT:-0} != 1 ]]
                printf '%s %s %s\n' "$ID" "$(<"$STATE/container")" "${OWNER:-cliproxyapi}" ;;
            *'.PortBindings'*|*'.NetworkSettings.Ports'*) [[ $5 == "$ID" ]]; cat "$STATE/ports" ;;
            *'.Mounts'*) [[ $5 == "$ID" ]]; printf 'volume %s /data true\n' "${MOCK_VOLUME:-b9r-proxy-llm-data}" ;;
            *'.Path'*) printf '/CLIProxyAPI/CLIProxyAPI\n["--config","%s"]\n%s\nMANAGEMENT_PASSWORD=%s\n' \
                "${CONFIG_PATH:-/data/config.yaml}" "${NETWORK_MODE:-bridge}" "${ENV_PASSWORD-}" ;;
            '{{.Image}}') printf 'sha256:%s\n' "${IMAGE_ID:-$ID}" ;;
            *'.NetworkSettings.Networks'*) printf 'b9r-workspaces %s\n' "$ID" ;;
            *) exit 99 ;;
        esac ;;
    container/run)
        [[ $* == *'--rm --interactive --network none --mount type=volume,source=b9r-proxy-llm-data,target=/data'* && $* != *--publish* ]]
        [[ ${FAIL_SEED:-0} != 1 ]]
        script=${*: -1}
        /bin/bash -ec "${script//\/data/$STATE/data}" ;;
    container/create)
        [[ -s $STATE/data/config.yaml && ! -e $STATE/container ]]
        [[ $* == *'--name b9r-proxy-llm --label dev.baibysitter.proxy=cliproxyapi'* &&
           $* == *'--env MANAGEMENT_PASSWORD= --entrypoint /CLIProxyAPI/CLIProxyAPI '* && $* != *--runtime* ]]
        [[ ${0##*/} != podman || $* != *--network* ]]
        : >"$STATE/ports"
        while (( $# )); do
            if [[ $1 == --publish ]]; then printf '%s -> 8317/tcp\n' "${2%:8317/tcp}" >"$STATE/ports"; fi
            shift
        done
        printf 'created\n' >"$STATE/container"
        printf '%s\n' "$ID" ;;
    container/start)
        [[ $3 == "$ID" ]]
        if [[ ${PORT_BUSY:-0} == 1 ]]; then echo 'fixture port already in use' >&2; exit 43; fi
        config="$STATE/data/config.yaml"
        grep -q '^  server-id:' "$config" || sed -i '/^server:/a\  server-id: 94c0ef8f-0c71-4742-ba42-026ccfd75cd4' "$config"
        printf 'running\n' >"$STATE/container" ;;
    container/exec)
        [[ $(<"$STATE/container") == running ]]
        if [[ ${*: -1} == *$'\nmanagement_snapshot' ]]; then
            script=${*: -1}
            /bin/bash -c "${script//\/data/$STATE/data}"
            exit
        fi
        if [[ ${*: -1} == *$'\nmanagement_apply' ]]; then
            [[ ! ${management_password+x} && ! ${management_confirm+x} ]]
            script=${*: -1}
            script=${script%$'\nmanagement_apply'}
            script=${script//\/data/$STATE/data}
            touch "$STATE/apply-attempted"
            rm -f "$STATE/writeback-done"
            if [[ ${CONCURRENT_EDIT:-0} == 1 ]]; then echo '# concurrent edit' >>"$STATE/data/config.yaml"; fi
            # Run the real transaction but mock the HTTP probe: no sockets or daemon.
            /bin/bash -c "$script"'
                sleep() { :; }
                management_probe() {
                    cp -- "$config" "$STATE/seen-config"
                    [[ ${FAIL_MANAGEMENT:-0} != 1 ]] || return 1
                    # Model the vendor reload/writeback without host bcrypt.
                    # The fake hash is only a fixture marker; live CI checks real authentication.
                    if [[ ${NO_WRITEBACK:-0} == 1 ]]; then return 0; fi
                    if [[ ! -e $STATE/writeback-done ]]; then
                        python3 -c "
import hashlib, sys, yaml
from pathlib import Path
path = Path(sys.argv[1])
source = path.read_text()
password = sys.stdin.buffer.readline().rstrip(b\"\\n\").decode(\"ascii\")
assert yaml.safe_load(source)[\"management\"][\"secret-key\"] == password
management = dict((k.value, v) for k, v in yaml.compose(source).value)[\"management\"]
secret = dict((k.value, v) for k, v in management.value)[\"secret-key\"]
dollar = chr(36)
fake_hash = dollar + \"2b\" + dollar + \"10\" + dollar + hashlib.sha256(password.encode()).hexdigest()[:53]
path.write_text(source[:secret.start_mark.index] + chr(34) + fake_hash + chr(34) + source[secret.end_mark.index:])
" "$config" <<<"$management_password" || return
                        touch "$STATE/writeback-done"
                    fi
                    [[ ${FAIL_AFTER_REWRITE:-0} != 1 ]]
                }
                management_apply
            '
            exit
        fi
        if [[ ${*: -1} == *$'\nworkspace_apply' ]]; then
            script=${*: -1}
            script=${script%$'\nworkspace_apply'}
            script=${script//\/data/$STATE/data}
            if [[ ${CONCURRENT_EDIT:-0} == 1 ]]; then echo '# concurrent edit' >>"$STATE/data/config.yaml"; fi
            /bin/bash -c "$script"'
                sleep() { :; }
                workspace_inference_status() {
                    [[ ${FAIL_KEY_RELOAD:-0} != 1 ]] || return 1
                    if [[ -n $1 ]] && grep -Fq -- "$1" "$config"; then echo 200; else echo 401; fi
                }
                workspace_apply
            '
            exit
        fi
        if [[ $* == *'b9r-key 1000:1000' ]]; then
            test "$5" = 0 && test "$6" = "$WORKSPACE_ID"
            cat >"$STATE/guest-key"
            exit
        fi
        if [[ $3 == --interactive ]]; then
            if flock -n "$PROXY_LOCK_DIR" true; then
                printf 'proxy operation lock is not held during exec\n' >&2
                exit 98
            fi
            shift 3
            if [[ ${MOCK_TTY:-no} == yes ]]; then
                [[ $1 == --tty && -t 0 && -t 1 && -t 2 ]]
                shift
            fi
            [[ $1 == "$ID" && $2 == /CLIProxyAPI/CLIProxyAPI ]]
            shift 2
            printf '%s\0' "$@" >"$STATE/exec-args"
            if [[ ${MOCK_INPUT:-no} == yes ]]; then cat >"$STATE/exec-input"; fi
            printf 'upstream stdout\n'
            printf 'upstream stderr\n' >&2
            exit "${MOCK_EXEC_RC:-0}"
        fi
        [[ $3 == "$ID" && $4 == timeout && ${UNREADY:-0} != 1 ]]
        [[ $* == *'/dev/tcp/127.0.0.1/8317'* ]] ;;
    *) exit 99 ;;
esac
STUB
chmod +x "$scratch/bin/docker"
ln -s docker "$scratch/bin/podman"

# Args: expected exit code, command and arguments. Output saved for assertions.
expect() {
    local expected=$1 status=0
    shift
    "$@" >"$scratch/out" 2>"$scratch/err" || status=$?
    if [[ $expected != "$status" ]]; then
        printf 'Expected %s, got %s: %s\n' "$expected" "$status" "$*" >&2
        cat "$scratch/out" "$scratch/err" >&2
        return 1
    fi
}

"$cli" llm-proxy help | grep -Fq 'llm-proxy setup'
test -z "$("$cli" llm-proxy --list)"
for invalid in '' localhost:8317 :8317 127.0.0.1:0 127.0.0.1:65536 256.0.0.1:8317 127.00.0.1:8317 127.0.0.1:7/udp '[::1]:8317'; do
    expect 2 "$cli" llm-proxy setup --publish "$invalid"
    expect 2 "$cli" llm-proxy publish "$invalid"
done
expect 2 "$cli" llm-proxy setup --publish
expect 2 "$cli" llm-proxy status --publish none
expect 2 "$cli" llm-proxy publish none
expect 2 "$cli" llm-proxy unpublish none
expect 2 "$cli" llm-proxy exec
expect 2 "$cli" llm-proxy exec --
expect 2 "$cli" llm-proxy management enable extra
expect 2 "$cli" llm-proxy management disable
expect 1 setsid -w "$cli" llm-proxy management enable </dev/null
grep -Fq 'requires an interactive terminal' "$scratch/err"
test ! -e "$CALLS"

expect 0 "$cli" llm-proxy status
grep -Fq 'unconfigured (optional)' "$scratch/out"
expect 0 "$scratch/hooks/update/10-llm-proxy"
if grep -Eq 'image |container (create|start|stop)|volume' "$CALLS"; then exit 1; fi
expect 42 env DENIED=1 "$cli" llm-proxy status
grep -Fxq 'fixture daemon denied' "$scratch/err"
if grep -Eq 'container (create|start|exec|run)|volume' "$CALLS"; then exit 1; fi

# Fresh bind choices on each kind of connection. Exact port maps exclude callback publication.
fresh_bind() {
    local expected=$1
    shift
    rm -rf -- "$STATE"
    mkdir "$STATE"
    expect 0 "$@"
    test "$(<"$STATE/ports")" = "$expected"
}
# CLIProxyAPI inference setup must work with PyYAML alone.
mkdir "$scratch/block-bcrypt"
printf 'raise ImportError("fixture: bcrypt deliberately blocked")\n' >"$scratch/block-bcrypt/bcrypt.py"
: >"$CALLS"
fresh_bind '127.0.0.1:8317 -> 8317/tcp' env PYTHONPATH="$scratch/block-bcrypt" "$cli" llm-proxy setup
test "$(grep -Fc 'context inspect' "$CALLS")" = 1
grep -Fq 'docker: --host unix:///var/run/docker.sock network inspect ' "$CALLS"
: >"$CALLS"
expect 1 "$cli" llm-proxy setup --publish 0.0.0.0:8317
grep -Fq 'conflicts with existing bindings' "$scratch/err"
test "$(<"$STATE/ports")" = '127.0.0.1:8317 -> 8317/tcp'
if grep -Eq 'container (create|start|stop|rename|rm)|volume' "$CALLS"; then exit 1; fi
fresh_bind '127.0.0.1:1455 -> 8317/tcp' "$cli" llm-proxy setup --publish 127.0.0.1:1455
expect 0 "$cli" llm-proxy publish 127.0.0.1:1455
grep -Fq 'already has the requested binding' "$scratch/out"
: >"$CALLS"
expect 0 "$scratch/hooks/update/10-llm-proxy"
expect 0 env IMAGE_ID=older-image "$cli" llm-proxy status
grep -Fq 'image is outdated' "$scratch/out"
expect 0 env NO_TARGET_IMAGE=1 "$cli" llm-proxy status
grep -Fq 'not available locally' "$scratch/out"
if grep -Eq 'image pull|container (create|start|stop|rename|rm)|volume' "$CALLS"; then exit 1; fi
fresh_bind '192.0.2.1:18317 -> 8317/tcp' "$cli" llm-proxy setup --publish 192.0.2.1:18317
expect 0 "$cli" llm-proxy publish 192.0.2.1:18317
grep -Fq 'already has the requested binding' "$scratch/out"
fresh_bind '' "$cli" llm-proxy setup --publish none
fresh_bind '' env ENDPOINT=ssh://fixture "$cli" llm-proxy setup
fresh_bind '' env DOCKER_HOST=tcp://fixture:2376 "$cli" llm-proxy setup
fresh_bind '' env DOCKER_HOST=tcp://fixture:2376 DOCKER_CONTEXT=default "$cli" llm-proxy setup
fresh_bind '' env B9R_ENGINE=podman "$cli" llm-proxy setup
expect 0 env B9R_ENGINE=podman "$cli" llm-proxy setup --publish none
expect 0 env B9R_ENGINE=podman "$cli" llm-proxy status
grep -Fq 'no host publication' "$scratch/out"

# Unsupported explicit binds fail before touching a network or volume.
rm -rf -- "$STATE"
mkdir "$STATE"
: >"$CALLS"
expect 1 env B9R_ENGINE=podman "$cli" llm-proxy setup --publish 127.0.0.1:8317
expect 1 env ENDPOINT=ssh://fixture "$cli" llm-proxy setup --publish 127.0.0.1:8317
expect 1 env DOCKER_HOST=tcp://fixture:2376 "$cli" llm-proxy setup --publish 127.0.0.1:8317
if grep -Eq 'container (create|start|run)|volume|network' "$CALLS"; then exit 1; fi

# A seed failure leaves an owned volume, not a half-initialized container.
expect 1 env FAIL_SEED=1 "$cli" llm-proxy setup
grep -Fq 'no service container was started' "$scratch/err"
test -d "$STATE/data"
test ! -e "$STATE/container"
expect 1 env VOLUME_OWNER=foreign "$cli" llm-proxy setup
grep -Fq 'volume b9r-proxy-llm-data is already in use' "$scratch/err"
test ! -e "$STATE/data/config.yaml"

# A port allocation failure is propagated. A retry reuses the same stopped container.
expect 43 env PORT_BUSY=1 "$cli" llm-proxy setup
config="$STATE/data/config.yaml"
grep -Fxq '  allow-remote: false' "$config"
grep -Fxq '  secret-key: ""' "$config"
grep -Fxq '  disable-control-panel: true' "$config"
grep -Eq '^    - "[0-9a-f]{64}"$' "$config"
test "$(stat -c %a "$config")" = 600
# Model operator data and an existing non-default binding, including a legacy setting.
printf '  # synthetic operator config\n' >>"$config"
sed -i '/^server:/a\  server-id: 94c0ef8f-0c71-4742-ba42-026ccfd75cd4' "$config"
printf 'synthetic sign-in sentinel\n' >"$STATE/data/auth/test"
cp "$config" "$scratch/saved-config"
printf '0.0.0.0:8317 -> 8317/tcp\n' >"$STATE/ports"
: >"$CALLS"
expect 1 "$cli" llm-proxy status
grep -Fq 'container is created' "$scratch/err"
grep -Fxq '0.0.0.0:8317 -> 8317/tcp' "$scratch/out"
expect 1 env BAD_INSPECT=1 "$cli" llm-proxy status
grep -Fq 'could not inspect the existing container' "$scratch/err"
expect 1 env OWNER=foreign "$cli" llm-proxy setup
grep -Fq 'the container name is already in use' "$scratch/err"
for bind in none 127.0.0.1:8317; do
    expect 1 "$cli" llm-proxy setup --publish "$bind"
    grep -Fq 'conflicts with existing bindings' "$scratch/err"
done
if grep -Eq 'container (create|start|exec|run|rm)|volume|network' "$CALLS"; then exit 1; fi
expect 0 "$cli" llm-proxy setup --publish 0.0.0.0:8317
expect 0 "$cli" llm-proxy setup
expect 0 "$cli" llm-proxy status
grep -Fxq '0.0.0.0:8317 -> 8317/tcp' "$scratch/out"
expect 1 env UNREADY=1 "$cli" llm-proxy status
grep -Fq 'container is running but port 8317 is not ready' "$scratch/err"
expect 1 env UNREADY=1 "$cli" llm-proxy setup
grep -Fq 'port 8317 did not become ready' "$scratch/err"
test "$(grep -c 'container start' "$CALLS")" = 1
if grep -Eq 'container (create|run|rm|restart|logs)|volume (create|rm)|network (create|rm)' "$CALLS"; then exit 1; fi
: >"$CALLS"
expect 0 "$cli" llm-proxy publish 0.0.0.0:8317
grep -Fq 'already has the requested binding' "$scratch/out"
if grep -Eq 'container (create|start|stop|rename|rm)|volume|network' "$CALLS"; then exit 1; fi

# Existing data is reused even when there is no container (e.g. a failed create).
rm "$STATE/container"
expect 0 "$cli" llm-proxy setup --publish none
cmp "$config" "$scratch/saved-config"
grep -Fxq 'synthetic sign-in sentinel' "$STATE/data/auth/test"
key=$(grep -oE '[a-f0-9]{64}' "$config")
if grep -Fq -- "$key" "$CALLS" "$scratch/out" "$scratch/err"; then exit 1; fi
test ! -e "$scratch/config.sh"

# Rebinds are guarded before mutation, including another checkout's staging name.
: >"$CALLS"
expect 0 "$cli" llm-proxy unpublish
grep -Fq 'already has the requested binding' "$scratch/out"
expect 1 env B9R_ENGINE=podman "$cli" llm-proxy publish 0.0.0.0:8317
expect 1 env ENDPOINT=ssh://fixture "$cli" llm-proxy publish 0.0.0.0:8317
expect 1 env DOCKER_HOST=tcp://fixture:2376 "$cli" llm-proxy unpublish
for operation in setup publish unpublish; do
    expect 1 env STALE_NAME=b9r-proxy-llm-previous "$cli" llm-proxy "$operation"
    grep -Fq 'a proxy replacement is in progress or interrupted' "$scratch/err"
done
expect 1 env STALE_NAME=b9r-proxy-llm-previous "$scratch/hooks/update/10-llm-proxy"
grep -Fq 'a proxy replacement is in progress or interrupted' "$scratch/err"
expect 2 "$cli" llm-proxy update
printf 'exited\n' >"$STATE/container"
expect 1 "$cli" llm-proxy publish
grep -Fq 'require a running managed proxy' "$scratch/err"
printf 'running\n' >"$STATE/container"
printf '127.0.0.1:8317 -> 8317/tcp\n127.0.0.1:18319 -> 18319/tcp\n' >"$STATE/ports"
expect 1 "$cli" llm-proxy unpublish
grep -Fq 'cannot replace a proxy with additional or non-IPv4 port mappings' "$scratch/err"
if grep -Eq 'container (create|start|stop|rename|rm)|volume' "$CALLS"; then exit 1; fi

# Proxy exec passes exact arguments (including new provider flags), streams and status.
printf 'running\n' >"$STATE/container"
: >"$CALLS"
for override in OWNER=foreign MOCK_VOLUME=foreign VOLUME_OWNER=foreign; do
    expect 1 env "$override" "$cli" llm-proxy exec --help
done
printf 'exited\n' >"$STATE/container"
expect 1 "$cli" llm-proxy exec --help
grep -Fq 'exec requires a running managed proxy' "$scratch/err"
if grep -Eq 'container (create|start|exec|stop|rename|rm)|volume create' "$CALLS"; then exit 1; fi

printf 'running\n' >"$STATE/container"
args=(--future-provider-login --config '/data/provider config.yaml' '--example=a;b' '*' '--' '')
printf '%s\0' --config /data/config.yaml "${args[@]}" >"$scratch/expected-args"
printf 'synthetic input\n' >"$scratch/input"
expect 43 env MOCK_EXEC_RC=43 MOCK_INPUT=yes "$cli" llm-proxy exec -- "${args[@]}" <"$scratch/input"
cmp "$scratch/expected-args" "$STATE/exec-args"
cmp "$scratch/input" "$STATE/exec-input"
grep -Fxq 'upstream stdout' "$scratch/out"
grep -Fxq 'upstream stderr' "$scratch/err"

# A positional word is still passed to the fixed binary, never executed as a shell.
expect 0 env B9R_ENGINE=podman "$cli" llm-proxy exec /bin/sh -c 'echo not a shell command'
cmp <(printf '%s\0' --config /data/config.yaml /bin/sh -c 'echo not a shell command') "$STATE/exec-args"
grep -Fq 'podman: container exec --interactive ' "$CALLS"
export TEST_CLI="$cli"
MOCK_TTY=yes script -qefc '"$TEST_CLI" llm-proxy exec --claude-login --no-browser' /dev/null \
    </dev/null >"$scratch/tty-output"
cmp <(printf '%s\0' --config /data/config.yaml --claude-login --no-browser) "$STATE/exec-args"
grep -Fq 'docker: container exec --interactive --tty ' "$CALLS"
if grep -Eq 'container (create|start|stop|rename|rm)|volume create|network ' "$CALLS"; then exit 1; fi

# Management edits only its three scalars, even with spaces/quotes in the
# password and comments/other settings in a config the operator has edited.
sed -i -e 's/^  disable-control-panel: true$/  disable-control-panel: true # keep this comment/' \
    -e 's/^  allow-remote: false$/  allow-remote: false # keep this too/' "$config"
printf '\nrequests:\n  proxy-url: "http://example.invalid:8000"\n' >>"$config"
cp -p "$config" "$scratch/before-management"
sed 's/^  secret-key:.*/  secret-key: "legacy-plaintext"/' "$config" >"$scratch/plain-config"
test "$(python3 "$root/proxies/cliproxyapi/config-edit.py" check "$scratch/plain-config")" = false
printf '0.0.0.0:8317 -> 8317/tcp\n' >"$STATE/ports"
: >"$CALLS"
first='fixture # first " b9r \ path'
second='fixture $ second ! b9r'
drive=(python3 "$root/tests/management-tty.py")
enable=("$cli" llm-proxy management enable)
mkdir "$scratch/missing-module"
printf 'raise ImportError("fixture: missing PyYAML")\n' >"$scratch/missing-module/yaml.py"
expect 1 "${drive[@]}" env PYTHONPATH="$scratch/missing-module" "${enable[@]}" </dev/null
grep -Fq 'sudo apt install python3-yaml' "$scratch/out"
test ! -s "$CALLS"
expect 1 "${drive[@]}" env PYTHONPATH="$scratch/block-bcrypt" "${enable[@]}" <<<""
grep -Fq 'management enable cancelled' "$scratch/out"
for override in OWNER=foreign MOCK_VOLUME=foreign VOLUME_OWNER=foreign CONFIG_PATH=/elsewhere.yaml \
    NETWORK_MODE=host ENV_PASSWORD=override; do
    expect 1 "${drive[@]}" env "$override" "${enable[@]}" </dev/null
    if grep -Fq 'New management password' "$scratch/out"; then exit 1; fi
done
# Validate before prompting, including YAML shadowing and symlinks.
for extra in $'management:\n  allow-remote: true' 'remote-management: {}' \
    $'other: &anchor {}\nmerged: { <<: *anchor }' $'home:\n  enabled: true'; do
    printf '%s\n' "$extra" >>"$config"
    expect 1 "${drive[@]}" "${enable[@]}" </dev/null
    grep -Fq 'cannot safely edit' "$scratch/out"
    cp -p "$scratch/before-management" "$config"
done
mv "$config" "$config.real"
ln -s config.real "$config"
expect 1 "${drive[@]}" "${enable[@]}" </dev/null
test -L "$config"
mv -T "$config.real" "$config"

expect 1 "${drive[@]}" "${enable[@]}" <<<""
expect 1 "${drive[@]}" "${enable[@]}" < <(printf '%s\n\004\n' "$first")
expect 130 "${drive[@]}" "${enable[@]}" < <(printf '%s\n\003\n' "$first")
expect 1 "${drive[@]}" "${enable[@]}" < <(printf '%s\n' "$first" "$second")
grep -Fq 'management password not confirmed' "$scratch/out"
test ! -e "$STATE/apply-attempted"
cmp "$scratch/before-management" "$config"

# An unpublished proxy can still enable management. Warn before the prompt and
# suggest the separate host publish command only on the standard Docker socket.
: >"$STATE/ports"
expect 1 "${drive[@]}" env FAIL_MANAGEMENT=1 "${enable[@]}" < <(printf '%s\n' "$first" "$first")
grep -Fq 'previous configuration restored' "$scratch/out"
grep -Fxq '  allow-remote: true # keep this too' "$STATE/seen-config"
cmp "$scratch/before-management" "$config"
expect 0 "${drive[@]}" env PYTHONPATH="$scratch/block-bcrypt" "${enable[@]}" < <(printf '%s\n' "$first" "$first")
grep -Fq 'Current host bind: none (no published port)' "$scratch/out"
grep -Fq 'CLIProxyAPI allow-remote: false -> true on confirmation' "$scratch/out"
grep -Fq 'workspaces on the shared bridge' "$scratch/out"
grep -Fxq '  allow-remote: true # keep this too' "$config"
grep -Fq 'For host browser access, explicitly run: b9r llm-proxy publish' "$scratch/out"
awk '/Warning: the dashboard is not accessible through a host port/{warning=NR}
    /allow-remote: false -> true on confirmation/{remote=NR}
    /New management password/{prompt=NR}
    END{exit !(warning && remote && prompt && warning < prompt && remote < prompt)}' "$scratch/out"
test ! -s "$STATE/ports"
for selection in B9R_ENGINE=podman ENDPOINT=ssh://fixture; do
    expect 1 "${drive[@]}" env "$selection" "${enable[@]}" <<<""
    grep -Fq 'Warning: the dashboard is not accessible through a host port' "$scratch/out"
    if grep -Fq 'explicitly run: b9r llm-proxy publish' "$scratch/out"; then exit 1; fi
done
test ! -s "$STATE/ports"
printf '0.0.0.0:8317 -> 8317/tcp\n' >"$STATE/ports"

expect 0 "${drive[@]}" "${enable[@]}" < <(printf '%s\n' "$first" "$first")
grep -Fq 'Current host bind: 0.0.0.0:8317' "$scratch/out"
grep -Fq 'expose the dashboard and API outside loopback' "$scratch/out"
if grep -Fq 'not accessible through a host port' "$scratch/out"; then exit 1; fi
grep -Fq 'CLIProxyAPI allow-remote: true -> true on confirmation' "$scratch/out"
awk '/Current host bind: /{bind=NR} /Confirm management password: /{confirm=NR}
    END{exit !(bind && confirm && bind < confirm)}' "$scratch/out"
grep -Eq '^  secret-key: "\$2b\$10\$[./A-Za-z0-9]{53}"$' "$config"
grep -Fxq '  disable-control-panel: false # keep this comment' "$config"
cmp <(grep -vE '^  (allow-remote|secret-key|disable-control-panel):' "$scratch/before-management") \
    <(grep -vE '^  (allow-remote|secret-key|disable-control-panel):' "$config")
cp -p "$config" "$scratch/first-management"
expect 0 "${drive[@]}" env NO_TARGET_IMAGE=1 SHELLOPTS=allexport:xtrace "${enable[@]}" < <(printf '%s\n' "$second" "$second")
if cmp -s "$scratch/first-management" "$config"; then exit 1; fi
cp -p "$config" "$scratch/rotated-management"

# Successful auth without durable writeback is not a successful management update.
expect 1 "${drive[@]}" env NO_WRITEBACK=1 "${enable[@]}" < <(printf '%s\n' "$first" "$first")
grep -Fq 'previous configuration restored' "$scratch/out"
cmp "$scratch/rotated-management" "$config"
test ! -e "$STATE/data/.b9r-management"

# Failed auth after an upstream rewrite must preserve the backup rather than
# overwrite a changed config; the candidate's exact digest no longer matches.
expect 1 "${drive[@]}" env FAIL_AFTER_REWRITE=1 "${enable[@]}" < <(printf '%s\n' "$first" "$first")
grep -Fq 'could not safely roll back' "$scratch/out"
cmp "$scratch/rotated-management" "$STATE/data/.b9r-management/original"
mv -T "$STATE/data/.b9r-management/original" "$config"
rm -r "$STATE/data/.b9r-management"

# Failed verification really saw the new candidate; rollback restores the old bytes.
expect 1 "${drive[@]}" env FAIL_MANAGEMENT=1 "${enable[@]}" < <(printf '%s\n' "$first" "$first")
grep -Fq 'previous configuration restored' "$scratch/out"
if cmp -s "$STATE/seen-config" "$config"; then exit 1; fi
cmp "$scratch/rotated-management" "$config"
test ! -e "$STATE/data/.b9r-management"
test "$(stat -c %a "$config")" = 600
expect 1 "${drive[@]}" env CONCURRENT_EDIT=1 "${enable[@]}" < <(printf '%s\n' "$first" "$first")
grep -Fq 'config changed or could not be staged' "$scratch/out"
cmp <(cat "$scratch/rotated-management"; echo '# concurrent edit') "$config"
test ! -e "$STATE/data/.b9r-management"

grep -Fxq 'synthetic sign-in sentinel' "$STATE/data/auth/test"
test "$(<"$STATE/ports")" = '0.0.0.0:8317 -> 8317/tcp'
test "$(<"$STATE/container")" = running
if grep -Fq -e "$first" -e "$second" -- "$CALLS" "$scratch/out" "$scratch/err" "$config"; then exit 1; fi
if grep -Eq 'container (restart|create|start|stop|rename|rm)|volume create|network ' "$CALLS"; then exit 1; fi

# The same transaction serializes key edits, preserves the operator's bytes,
# and does not deliver a credential when the reload could not be verified.
export WORKSPACE_NAME=fixture WORKSPACE_ID=abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789
proxy="$scratch/proxies/cliproxyapi/proxy.sh"
cp -p "$config" "$scratch/before-key"
expect 1 env FAIL_KEY_RELOAD=1 "$cli" llm-proxy setup
cmp "$scratch/before-key" "$config"
test ! -e "$STATE/guest-key"
expect 0 env PYTHONPATH="$scratch/block-bcrypt" "$cli" llm-proxy setup
key=$(<"$STATE/guest-key")
[[ $key =~ ^b9r-ws\.fixture\.$WORKSPACE_ID\.[0-9a-f]{64}$ ]]
expect 0 "$cli" llm-proxy setup
[[ $(<"$STATE/guest-key") == "$key" ]]
test "$(grep -Fc -- "$key" "$config")" = 1
if grep -Fq -- "$key" "$CALLS" "$scratch/out" "$scratch/err"; then exit 1; fi
prior_call_count=$(wc -l <"$CALLS")
expect 0 env PYTHONPATH="$scratch/block-bcrypt" NO_TARGET_IMAGE=1 IMAGE_ID=older-image bash "$proxy" revoke docker "$WORKSPACE_ID"
if tail -n "+$((prior_call_count + 1))" "$CALLS" | grep -Eq 'image inspect|container inspect --format \{\{\.Image\}\}'; then
    exit 1
fi
cmp "$scratch/before-key" "$config"
expect 0 bash "$proxy" issue docker "$WORKSPACE_ID"
[[ $(<"$STATE/guest-key") != "$key" ]]
if grep -Fq -- "$key" "$config"; then exit 1; fi
