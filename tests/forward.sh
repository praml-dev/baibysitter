#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "$0")/.." && pwd)
cli="$root/b9r"
scratch=$(mktemp -d)
# Isolate the fixture from the real Git SSH relay and its grants.
export B9R_GIT_SSH_DIR=none B9R_GIT_RELAY_STATE="$scratch/git-ssh"
trap 'rm -rf -- "$scratch"' EXIT

network_id=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
workspace_id=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
relay_id=cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc
export MOCK_NETWORK_ID=$network_id MOCK_WORKSPACE_ID=$workspace_id MOCK_RELAY_ID=$relay_id
export MOCK_FORWARD_ROWS= MOCK_LIST_ROWS= MOCK_PORT_ROWS=
export MOCK_DOCKER_LOG="$scratch/docker.log" MOCK_REPO_ROOT=$root
: >"$MOCK_DOCKER_LOG"
mkdir "$scratch/bin"
cat >"$scratch/bin/docker" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$MOCK_DOCKER_LOG"
case "$1" in
    network)
        if [[ ${*: -1} == b9r-internet-bridge ]]; then
            printf '%s local bridge false egress\n' "$MOCK_NETWORK_ID"
        else
            printf '%s b9r-workspaces local bridge true false workspace true false isolated\n' "$MOCK_NETWORK_ID"
        fi ;;
    ps)
        [[ $* == *'--filter label=dev.baibysitter.forward=true'* ]]
        [[ $* == *'--filter label=dev.baibysitter.forward.protocol=tcp'* ]]
        [[ $* == *'--filter label=com.docker.compose.project'* ]]
        [[ $* == *'--filter label=com.docker.compose.service=relay'* ]]
        case "${*: -1}" in
            '{{.Label "dev.baibysitter.forward.port"}}') printf '%s\n' "$MOCK_PORT_ROWS" ;;
            *'.State'*) printf '%s\n' "$MOCK_LIST_ROWS" ;;
            *) [[ $* == *'--filter label=dev.baibysitter.forward.port='* ]]; printf '%s\n' "$MOCK_FORWARD_ROWS" ;;
        esac ;;
    inspect)
        format=$5
        name=${*: -1}
        case "$format" in
            '{{.Id}}')
                [[ $name == dev-001 || $name == default ]] || exit 1
                printf '%s\n' "$MOCK_WORKSPACE_ID" ;;
            *'{{.HostConfig.Runtime}}'*)
                [[ $name == dev-001 || $name == default ]] || exit 1
                printf '%s runc true\nrunning %s\n' "$MOCK_WORKSPACE_ID" "$MOCK_NETWORK_ID" ;;
            *'{{.Config.Image}}'*'dev.baibysitter.forward.target-port'*)
                [[ $name == "$MOCK_RELAY_ID" ]]
                printf 'docker.io/alpine/socat:1.8.1.3 true tcp dev-001 8080 8081 b9r-forward-tcp-8080 relay\n' ;;
            *) exit 98 ;;
        esac ;;
    compose)
        if [[ $2 == version ]]; then printf '2.40.3\n'; exit 0; fi
        [[ $* == *"--file $MOCK_REPO_ROOT/proxies/forward/compose.yaml --env-file /dev/null"* ]]
        case "$*" in
            *' config --quiet')
                [[ ${B9R_FORWARD_IMAGE-} == docker.io/alpine/socat:* ]]
                [[ ${B9R_FORWARD_HOST_PORT-} =~ ^[0-9]+$ ]]
                [[ ${B9R_FORWARD_WORKSPACE-} =~ ^(dev-001|default)$ ]]
                [[ ${B9R_FORWARD_TARGET_PORT-} =~ ^[0-9]+$ ]] ;;
            *' up --detach --no-deps --wait '*relay)
                [[ $* == *"--project-name b9r-forward-tcp-$B9R_FORWARD_HOST_PORT"* ]]
                [[ $* == *'--wait-timeout 20 relay' ]] ;;
            *' rm --force --stop relay')
                [[ $* == *'--project-name b9r-forward-tcp-8080'* ]] ;;
            *) printf 'Unexpected Compose fixture command: %s\n' "$*" >&2; exit 99 ;;
        esac ;;
    *) printf 'Unexpected Docker fixture command: %s\n' "$*" >&2; exit 99 ;;
esac
STUB
chmod +x "$scratch/bin/docker"
export PATH="$scratch/bin:$PATH"
export B9R_ENGINE=docker B9R_RUNTIME=runc B9R_NO_UPDATE_CHECK=1
unset B9R_CURRENT_NAME

"$cli" forward help | grep -q 'HOST_PORT:WORKSPACE:TARGET_PORT'
"$cli" unforward help | grep -q 'HOST_PORT'
"$cli" forward --list >"$scratch/list"
test ! -s "$scratch/list"
mkdir "$scratch/completion-bin-forward"
cat >"$scratch/completion-bin-forward/b9r" <<'STUB'
#!/usr/bin/env bash
[[ $1 == list ]] && printf 'alpha\nbeta\n'
STUB
chmod +x "$scratch/completion-bin-forward/b9r"
completion_path=$PATH
PATH="$scratch/completion-bin-forward:$PATH"
test "$("$cli" forward --complete 1 '8080:')" = $'8080:alpha:\n8080:beta:'
test -z "$("$cli" forward --complete 1 '8080:alpha:')"
test -z "$("$cli" forward --complete 1 '0:')"
PATH=$completion_path
test ! -s "$MOCK_DOCKER_LOG"

for value in '0:dev-001:80' '65536:dev-001:80' '80:dev-001:0' '80:dev-001:65536' \
    '80:dev-001:80/tcp' '80:dev-001:80/udp' '80:bad name:80'; do
    if "$cli" forward "$value" >"$scratch/out" 2>&1; then
        printf 'Accepted invalid forwarding rule: %s\n' "$value" >&2
        exit 1
    fi
done
for value in 0 65536 8080/tcp 8080/udp; do
    if "$cli" unforward "$value" >"$scratch/out" 2>&1; then exit 1; fi
done
MOCK_PORT_ROWS=$'8081\n8082' result=$("$cli" unforward --complete 1 '')
test "$result" = $'8081\n8082'
grep -Fq -- '--format {{.Label "dev.baibysitter.forward.port"}}' "$MOCK_DOCKER_LOG"
: >"$MOCK_DOCKER_LOG"
if "$cli" forward 8080 >"$scratch/out" 2>&1; then exit 1; fi
grep -q 'no active workspace' "$scratch/out"
if B9R_CURRENT_NAME='bad name' "$cli" forward 8082:8081 >"$scratch/out" 2>&1; then exit 1; fi
if B9R_CURRENT_NAME=dev-001 "$cli" forward 8082:0 >"$scratch/out" 2>&1; then exit 1; fi
test ! -s "$MOCK_DOCKER_LOG"

B9R_CURRENT_NAME=default "$cli" forward 8081:dev-001:8080 | grep -q '0.0.0.0:8081/tcp'
grep -Fq 'TCP:${B9R_FORWARD_WORKSPACE' "$root/proxies/forward/compose.yaml"
grep -Fq -- '--project-name b9r-forward-tcp-8081' "$MOCK_DOCKER_LOG"
B9R_CURRENT_NAME=dev-001 "$cli" forward 8080 | grep -q 'dev-001:8080'
B9R_CURRENT_NAME=dev-001 "$cli" forward 8082:8081 | grep -q 'dev-001:8081'
MOCK_FORWARD_ROWS="$relay_id dev-001 8081"
MOCK_LIST_ROWS="$relay_id running 8080 dev-001 8081"
"$cli" forward >"$scratch/rules"
grep -q 'TARGET_PORT' "$scratch/rules"
grep -q 'dev-001 .*8081' "$scratch/rules"
"$cli" forward 8080:dev-001:8081 | grep -q 'Already forwarding'
if "$cli" forward 8080:default:8081 >"$scratch/conflict" 2>&1; then exit 1; fi
grep -q 'already forwarded' "$scratch/conflict"
"$cli" unforward 8080 | grep -q 'Removed forwarding'
grep -Fq -- '--project-name b9r-forward-tcp-8080' "$MOCK_DOCKER_LOG"
grep -Fq 'rm --force --stop relay' "$MOCK_DOCKER_LOG"

source "$root/lib/defaults.sh"
[[ $B9R_DEFAULT_FORWARD_IMAGE == docker.io/alpine/socat:* ]]
! grep -Eq 'command -v docker|B9R_ENGINE == docker' "$root/lib/forward.sh" "$root/hooks/update/30-forwarding"
printf 'TCP forwarding Compose CLI validation checks passed.\n'
