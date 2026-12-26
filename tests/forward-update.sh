#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "$0")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
trap 'printf "Forward update fixture failed at line %s\n" "$LINENO" >&2; tail -n 40 "$scratch/out" "$scratch/err" "$CALLS" >&2' ERR
mkdir -p "$scratch/bin"
export PATH="$scratch/bin:$PATH" B9R_ENGINE=docker B9R_RUNTIME=builtin CALLS="$scratch/calls"
printf -v WS '%064d' 1
printf -v NET '%064d' 2
printf -v NEW '%064d' 3
printf -v OLD '%064d' 4
export WS NET NEW OLD
cat >"$scratch/bin/docker" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$CALLS"
case "$1" in
    ps)
        printf 'aaa b9r-forward-tcp-8080 ws %s 8080 8081 running tcp\n' "$WS"
        printf 'bbb b9r-forward-tcp-8082 ws %s 8082 8083 exited tcp\n' "$WS" ;;
    network)
        printf '%s b9r-workspaces local bridge false workspace true true\n' "$NET" ;;
    pull) [[ ${FAIL_PULL-} != yes ]] ;;
    image) printf 'sha256:%s\n' "$NEW" ;;
    inspect)
        case "$*" in
            *'{{.Image}}'*) if [[ ${CURRENT-} == yes ]]; then printf 'sha256:%s\n' "$NEW"; else printf 'sha256:%s\n' "$OLD"; fi ;;
            *'.State.Status'*) printf 'running builtin true %s\n' "$NET" ;;
            *) if [[ ${STALE-} == yes ]]; then printf '%s builtin true\n' "$OLD"; else printf '%s builtin true\n' "$WS"; fi ;;
        esac ;;
    rm) : ;;
    run|create)
        if [[ ${FAIL_CREATE-} == yes ]]; then exit 31; fi ;;
    *) exit 99 ;;
esac
STUB
chmod +x "$scratch/bin/docker"
run() {
    local expected=$1 status=0
    shift
    : >"$CALLS"
    env "$@" "$root/hooks/update/30-forwarding" >"$scratch/out" 2>"$scratch/err" || status=$?
    [[ $status == "$expected" ]]
}
run 0
source "$root/lib/defaults.sh"
grep -Fxq "pull $B9R_DEFAULT_FORWARD_IMAGE" "$CALLS"
grep -Fxq 'rm --force aaa' "$CALLS"
grep -Fxq 'rm --force bbb' "$CALLS"
grep -Fq 'run --detach --name b9r-forward-tcp-8080' "$CALLS"
grep -Fq 'create --name b9r-forward-tcp-8082' "$CALLS"
grep -Fq "dev.baibysitter.forward.target=$WS" "$CALLS"
run 0 CURRENT=yes
! grep -Eq '^(rm|run|create) ' "$CALLS"
run 1 FAIL_PULL=yes
! grep -Eq '^(rm|run|create) ' "$CALLS"
run 1 STALE=yes
! grep -Eq '^(rm|run|create) ' "$CALLS"
grep -Fq 'targets a different workspace' "$scratch/err"
run 1 FAIL_CREATE=yes
grep -Fq 'could not restore forwarding 8080:ws:8081' "$scratch/err"
run 0 B9R_ENGINE=podman
test ! -s "$CALLS"
echo 'Socat update preserves forwarding rules and skips unchanged images.'
