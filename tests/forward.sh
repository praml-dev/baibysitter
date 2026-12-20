#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "$0")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT

# CLI help and list behavior do not require Docker.
"$root/b9r" forward help | grep -q 'HOST_PORT:WORKSPACE:TARGET_PORT'
"$root/b9r" unforward help | grep -q 'HOST_PORT'
"$root/b9r" forward --list >"$scratch/list"

for value in '0:dev-001:80' '65536:dev-001:80' '80:dev-001:0' '80:dev-001:65536' \
    '80:dev-001:80/sctp' '80:dev-001:80/udp/extra' '80:bad name:80'; do
    if "$root/b9r" forward "$value" >/dev/null 2>&1; then
        printf 'Accepted invalid forwarding rule: %s\n' "$value" >&2
        exit 1
    fi
done
for value in 0 65536 8080/sctp 8080/udp/extra; do
    if "$root/b9r" unforward "$value" >/dev/null 2>&1; then
        printf 'Accepted invalid unforward rule: %s\n' "$value" >&2
        exit 1
    fi
done

# Exercise relay creation, idempotency, conflicts, protocol separation, and removal
# with an isolated Docker CLI fixture (never the host daemon).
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
        if [[ $6 == *'.State'* ]]; then printf '%s\n' "$MOCK_LIST_ROWS"; else printf '%s\n' "$MOCK_FORWARD_ROWS"; fi ;;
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
source "$root/lib/workspace.sh"
source "$root/lib/forward.sh"
export B9R_ENGINE=docker B9R_RUNTIME=builtin
forward_add 8081 dev-001 8080 tcp | grep -q '0.0.0.0:8081/tcp'
grep -q -- '--publish 0.0.0.0:8081:8081/tcp' "$MOCK_DOCKER_LOG"
grep -q 'TCP-LISTEN:8081,reuseaddr,fork TCP:dev-001:8080' "$MOCK_DOCKER_LOG"
MOCK_FORWARD_ROWS="$relay_id tcp dev-001 $target_id 8081 8080"
MOCK_LIST_ROWS="$relay_id running tcp 8081 dev-001 8080 $target_id"
forward_list >"$scratch/rules"
grep -q 'TARGET_PORT' "$scratch/rules"
grep -q '8080' "$scratch/rules"
forward_add 8081 dev-001 8080 tcp | grep -q 'Already forwarding'
if forward_add 8081 other 8080 tcp >"$scratch/conflict" 2>&1; then exit 1; fi
grep -q 'already forwarded' "$scratch/conflict"
forward_add 8081 dev-001 53 udp | grep -q '0.0.0.0:8081/udp'
grep -q -- '--publish 0.0.0.0:8081:8081/udp' "$MOCK_DOCKER_LOG"
grep -q 'UDP-RECVFROM:8081,reuseaddr,fork UDP:dev-001:53' "$MOCK_DOCKER_LOG"
forward_remove 8081 tcp | grep -q 'Removed forwarding'
grep -q "rm --force $relay_id" "$MOCK_DOCKER_LOG"

# The generated relay command uses a pinned image, restart policy, workspace DNS
# and a bounded socat session.
grep -Fq "'{{.ID}} {{.Label" "$root/lib/forward.sh"
source "$root/lib/defaults.sh"
[[ $B9R_DEFAULT_FORWARD_IMAGE == docker.io/alpine/socat:* ]]
grep -Fq 'forward_image=$B9R_DEFAULT_FORWARD_IMAGE' "$root/lib/forward.sh"
grep -Fq -- '--restart unless-stopped' "$root/lib/forward.sh"
grep -Fq -- '--publish "0.0.0.0:$host_port:$host_port/$protocol"' "$root/lib/forward.sh"
grep -Fq '"$listener:$host_port,reuseaddr,fork" "$transport:$workspace:$target_port"' "$root/lib/forward.sh"
grep -Fq 'relay_options=(-T 60)' "$root/lib/forward.sh"
grep -Fq 'forward_remove_workspace "$id" "$name"' "$root/lib/workspace.sh"

printf 'Forwarding CLI validation checks passed.\n'
