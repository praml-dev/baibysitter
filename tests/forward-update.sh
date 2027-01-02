#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "$0")/.." && pwd)
scratch=$(mktemp -d)
# Isolate the fixture from the real Git SSH relay and its grants.
export B9R_GIT_SSH_DIR=none B9R_GIT_RELAY_STATE="$scratch/git-ssh"
trap 'rm -rf -- "$scratch"' EXIT
mkdir -p "$scratch/bin"
export PATH="$scratch/bin:$PATH" B9R_ENGINE=docker B9R_RUNTIME=runc
export CALLS="$scratch/calls" MOCK_NETWORK_ID=$(printf '%064d' 2)
running=$'0000000000000000000000000000000000000000000000000000000000000010 alpha 8080 8081 running\n0000000000000000000000000000000000000000000000000000000000000011 beta 8082 8083 running'
stopped='0000000000000000000000000000000000000000000000000000000000000012 gamma 8084 8085 exited'
export MOCK_ROWS="$stopped"$'\n'"$running"
cat >"$scratch/bin/docker" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$CALLS"
case "$1" in
    pull) [[ ${FAIL_PULL-} != yes ]] ;;
    network)
        if [[ ${*: -1} == b9r-internet-bridge ]]; then
            printf '%s local bridge false egress\n' "$MOCK_NETWORK_ID"
        else
            printf '%s b9r-workspaces local bridge true false workspace true false isolated\n' "$MOCK_NETWORK_ID"
        fi ;;
    ps) printf '%s\n' "$MOCK_ROWS" ;;
    compose)
        if [[ $2 == version ]]; then printf '2.40.3\n'; exit 0; fi
        [[ $* == *'--file '*'/proxies/forward/compose.yaml --env-file /dev/null'* ]]
        case "$*" in
            *' config --quiet')
                [[ ${B9R_FORWARD_IMAGE-} == docker.io/alpine/socat:* ]]
                case "$B9R_FORWARD_WORKSPACE:$B9R_FORWARD_HOST_PORT:$B9R_FORWARD_TARGET_PORT" in
                    alpha:8080:8081|beta:8082:8083|gamma:8084:8085) ;;
                    *) printf 'Unexpected forward mapping %s\n' "$*" >&2; exit 98 ;;
                esac ;;
            *' up --detach --no-deps --wait '*relay)
                [[ $* == *"--project-name b9r-forward-tcp-$B9R_FORWARD_HOST_PORT"* ]]
                [[ ${FAIL_UP-} != "$B9R_FORWARD_HOST_PORT" ]] ;;
            *) printf 'Unexpected Compose command: %s\n' "$*" >&2; exit 99 ;;
        esac ;;
    *) printf 'Unexpected Docker command: %s\n' "$*" >&2; exit 99 ;;
esac
STUB
chmod +x "$scratch/bin/docker"
run() {
    local expected=$1 status=0
    shift
    : >"$CALLS"
    env B9R_ROOT="$root" "$@" "$root/hooks/update/30-forwarding" >"$scratch/out" 2>"$scratch/err" || status=$?
    if [[ $status != "$expected" ]]; then
        printf 'Expected status %s, got %s\nstdout:\n' "$expected" "$status" >&2
        cat "$scratch/out" "$scratch/err" >&2
        return 1
    fi
}

run 0
source "$root/lib/defaults.sh"
grep -Fxq "pull $B9R_DEFAULT_FORWARD_IMAGE" "$CALLS"
if grep -Fq -- '--project-name b9r-forward-tcp-8084' "$CALLS"; then
    printf 'Update touched a stopped forwarding rule:\n' >&2
    cat "$CALLS" >&2
    exit 1
fi
test "$(grep -c ' config --quiet$' "$CALLS")" = 2
test "$(grep -c ' up --detach --no-deps --wait ' "$CALLS")" = 2
grep -Fq -- '--project-name b9r-forward-tcp-8080' "$CALLS"
grep -Fq -- '--project-name b9r-forward-tcp-8082' "$CALLS"

for idle_rows in '' "$stopped"; do
    run 0 MOCK_ROWS="$idle_rows"
    test "$(wc -l <"$CALLS")" = 1
    grep -q '^ps ' "$CALLS"
done

run 1 FAIL_PULL=yes
test "$(grep -c '^pull ' "$CALLS")" = 1
! grep -Fq ' config --quiet' "$CALLS"
run 1 FAIL_UP=8082
test "$(grep -c ' up --detach --no-deps --wait ' "$CALLS")" = 2

# Unsupported configuration is rejected before hooks run by b9r update (tests/update.sh).
! grep -Eq 'command -v docker|B9R_ENGINE == docker' "$root/hooks/update/30-forwarding"
printf 'Compose forwarding update checks passed.\n'
