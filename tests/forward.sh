#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "$0")/.." && pwd)
cli="$root/b9r"
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT

# Isolated Docker CLI fixture (including for rejected commands).
network_id=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
target_id=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
relay_id=cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc
export MOCK_NETWORK_ID=$network_id MOCK_TARGET_ID=$target_id MOCK_RELAY_ID=$relay_id MOCK_FORWARD_ROWS= MOCK_LIST_ROWS=
export MOCK_DOCKER_LOG="$scratch/docker.log"
: >"$MOCK_DOCKER_LOG"
mkdir "$scratch/bin"
cat >"$scratch/bin/docker" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$MOCK_DOCKER_LOG"
case "$1:$2" in
    network:inspect) printf '%s b9r-workspaces local bridge false workspace true true\n' "$MOCK_NETWORK_ID" ;;
    ps:--all)
        [[ $* == *'--filter label=dev.baibysitter.forward=true --filter label=dev.baibysitter.forward.protocol=tcp'* ]]
        if [[ ${*: -1} == *'.State'* ]]; then printf '%s\n' "$MOCK_LIST_ROWS"; else printf '%s\n' "$MOCK_FORWARD_ROWS"; fi ;;
    inspect:--type)
        if [[ $5 == '{{.Id}}' ]]; then printf '%s\n' "$MOCK_TARGET_ID"
        elif [[ $5 == *'.State.Status'* ]]; then
            printf 'running builtin true %s\n' "$MOCK_NETWORK_ID"
        elif [[ $5 == *'.Config.Labels'* ]]; then
            printf '%s builtin true\n' "$MOCK_TARGET_ID"
        else exit 1; fi ;;
    run:--detach) printf '%s\n' "$MOCK_RELAY_ID" ;;
    rm:--force) : ;;
    *) printf 'Unexpected Docker fixture command: %s\n' "$*" >&2; exit 99 ;;
esac
STUB
chmod +x "$scratch/bin/docker"
export PATH="$scratch/bin:$PATH"
export B9R_ENGINE=docker B9R_RUNTIME=builtin B9R_NO_UPDATE_CHECK=1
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
test "$("$root/modules/forward" --complete 1 '8080:')" = $'8080:alpha:\n8080:beta:'
test -z "$("$root/modules/forward" --complete 1 '8080:alpha:')"
test -z "$("$root/modules/forward" --complete 1 '0:')"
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
    if "$cli" unforward "$value" >"$scratch/out" 2>&1; then
        printf 'Accepted invalid unforward rule: %s\n' "$value" >&2
        exit 1
    fi
done
mkdir "$scratch/completion-bin-unforward"
cat >"$scratch/completion-bin-unforward/b9r" <<'STUB'
#!/usr/bin/env bash
[[ $1 == forward ]] && printf 'BIND STATE WORKSPACE TARGET_PORT TARGET_ID RELAY\n0.0.0.0:8081 running alpha 80 abcdef relay1\n0.0.0.0:8082 orphaned beta 81 fedcba relay2\n'
STUB
chmod +x "$scratch/completion-bin-unforward/b9r"
completion_path=$PATH
PATH="$scratch/completion-bin-unforward:$PATH"
test "$("$root/modules/unforward" --complete 1 '')" = $'8081\n8082'
PATH=$completion_path
test ! -s "$MOCK_DOCKER_LOG"
if "$cli" forward 8080 >"$scratch/out" 2>&1; then exit 1; fi
grep -Fq 'no active workspace' "$scratch/out"
if B9R_CURRENT_NAME='bad name' "$cli" forward 8082:8081 >"$scratch/out" 2>&1; then exit 1; fi
if B9R_CURRENT_NAME=dev-001 "$cli" forward 8082:0 >"$scratch/out" 2>&1; then exit 1; fi
test ! -s "$MOCK_DOCKER_LOG"

B9R_CURRENT_NAME=default "$cli" forward 8081:dev-001:8080 | grep -q '0.0.0.0:8081/tcp'
grep -q -- '--publish 0.0.0.0:8081:8081/tcp' "$MOCK_DOCKER_LOG"
grep -q 'TCP-LISTEN:8081,reuseaddr,fork TCP:dev-001:8080' "$MOCK_DOCKER_LOG"
B9R_CURRENT_NAME=dev-001 "$cli" forward 8080 | grep -q 'dev-001:8080'
grep -q 'TCP-LISTEN:8080,reuseaddr,fork TCP:dev-001:8080' "$MOCK_DOCKER_LOG"
B9R_CURRENT_NAME=dev-001 "$cli" forward 8082:8081 | grep -q 'dev-001:8081'
grep -q 'TCP-LISTEN:8082,reuseaddr,fork TCP:dev-001:8081' "$MOCK_DOCKER_LOG"
MOCK_FORWARD_ROWS="$relay_id dev-001 $target_id 8081 8080"
MOCK_LIST_ROWS="$relay_id running 8081 dev-001 8080 $target_id"
"$cli" forward >"$scratch/rules"
grep -q 'TARGET_PORT' "$scratch/rules"
grep -q 'dev-001 .*8080' "$scratch/rules"
"$cli" forward 8081:dev-001:8080 | grep -q 'Already forwarding'
if "$cli" forward 8081:other:8080 >"$scratch/conflict" 2>&1; then exit 1; fi
grep -q 'already forwarded' "$scratch/conflict"
"$cli" unforward 8081 | grep -q 'Removed forwarding'
grep -q "rm --force $relay_id" "$MOCK_DOCKER_LOG"

source "$root/lib/defaults.sh"
[[ $B9R_DEFAULT_FORWARD_IMAGE == docker.io/alpine/socat:* ]]
grep -Fq -- '--restart unless-stopped' "$MOCK_DOCKER_LOG"
grep -Fq -- "$B9R_DEFAULT_FORWARD_IMAGE TCP-LISTEN:" "$MOCK_DOCKER_LOG"
grep -Fq 'forward_remove_workspace "$id" "$name"' "$root/lib/workspace.sh"

printf 'TCP forwarding CLI validation checks passed.\n'
