#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
trap 'printf "Workspace update fixture failed on line %s\n" "$LINENO" >&2; tail -n 40 "$scratch/out" "$scratch/err" "$CALLS" >&2' ERR
mkdir -p "$scratch/bin" "$scratch/checkout/proxies/cliproxyapi"
cp -a "$root/"{lib,images} "$scratch/checkout/"
export PATH="$scratch/bin:$PATH" B9R_ENGINE=docker B9R_RUNTIME=builtin B9R_CREATE_ARGS=--quiet
export CALLS="$scratch/calls" UPDATE="$scratch/checkout/lib/update-workspaces.sh"
printf -v TAGGED '%064d' 1
printf -v LEGACY '%064d' 2
printf -v PROBE '%064d' 3
printf -v NEW '%064d' 4
export TAGGED LEGACY PROBE NEW
export NAMES=$'tagged\nprobe'

cat >"$scratch/bin/docker" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
case "$1" in
    ps)
        case "$*" in
            *dev.baibysitter.managed=true*) printf '%s\n' "$NAMES" ;;
            *'{{.State}}'*) printf 'relay b9r-forward-tcp-8080 tagged %s 8080 8081 running tcp\n' "${RELAY_TARGET-$TAGGED}" ;;
            *) printf 'relay tagged %s\n' "${RELAY_TARGET-$TAGGED}" ;;
        esac ;;
    inspect)
        case "$*" in
            *dev.baibysitter.image*)
                if [[ ${*: -1} == "$TAGGED" ]]; then printf '%s\n' "${RECIPE-ubuntu-24.04}"; fi ;;
            *dev.baibysitter.shell-user*)
                if [[ ${*: -1} == "$LEGACY" ]]; then printf 'owner:1000:1000\n'; fi ;;
            *)
                case "${*: -1}" in
                    tagged)
                        id=$TAGGED
                        if [[ ${CHANGE_DURING_BUILD-} == yes ]] && grep -q '^build ' "$CALLS"; then id=$NEW; fi ;;
                    legacy) id=$LEGACY ;;
                    probe) id=$PROBE ;;
                    foreign) printf '%s builtin false\n' "$PROBE"; exit 0 ;;
                    *) exit 99 ;;
                esac
                printf '%s builtin true\n' "$id" ;;
        esac ;;
    info) : ;;
    pull) printf 'pull %s\n' "$2" >>"$CALLS"; [[ ${FAIL_PULL-} != yes ]] ;;
    run)
        [[ $* == *'--name b9r-forward-tcp-8080'* && $* == *'dev.baibysitter.forward.target-port=8081'* ]]
        [[ $* == *"dev.baibysitter.forward.target=$NEW"* ]]
        printf 'restore relay\n' >>"$CALLS"
        [[ ${FAIL_RESTORE-} != yes ]] ;;
    network)
        [[ $2 == inspect ]]
        printf '%s b9r-workspaces local bridge false workspace true true\n' "$NEW" ;;
    build)
        [[ $2 == --iidfile && $4 == --file && $6 == --quiet && $8 == --no-cache && $9 == "${5%/*/*}" ]]
        recipe_dir=${5%/*}
        printf 'build %s %s\n' "${recipe_dir##*/}" "$7" >>"$CALLS"
        if [[ ${FAIL_TAGGED_BUILD-} == yes && ${recipe_dir##*/} == ubuntu-24.04 ]]; then exit 19; fi
        printf '%s\n' "$NEW" >"$3" ;;
    create)
        [[ $2 == --name && $* == *' --label dev.baibysitter.managed=true '* ]]
        [[ $* =~ \ dev\.baibysitter\.image=([a-z0-9._-]+)\  ]]
        printf 'create %s %s\n' "$3" "${BASH_REMATCH[1]}" >>"$CALLS"
        [[ ! ( $3 == tagged && ${FAIL_CREATE-} == yes ) ]] || exit 33
        printf '%s\n' "$NEW" ;;
    start) printf 'start %s\n' "$2" >>"$CALLS" ;;
    exec)
        if [[ ${*: -2} == '/usr/local/bin/b9r-dind status' ]]; then printf 'ready\n'; fi ;;
    rm) [[ $2 == --force ]]; printf 'rm %s\n' "$3" >>"$CALLS" ;;
    *) exit 99 ;;
esac
STUB
chmod +x "$scratch/bin/docker"
ln -s docker "$scratch/bin/podman"
cat >"$scratch/checkout/proxies/cliproxyapi/proxy.sh" <<'STUB'
set -euo pipefail
printf '%s %s\n' "$1" "$3" >>"$CALLS"
[[ ! ( $1 == revoke && ${FAIL_REVOKE-} == yes ) ]]
STUB

run_tty() {
    local expected=$1 answers=$2 status=0
    : >"$CALLS"
    printf '%s' "$answers" | timeout 15s script -qefc 'bash "$UPDATE"' /dev/null >"$scratch/out" 2>"$scratch/err" || status=$?
    [[ $status == "$expected" ]]
}

: >"$CALLS"
printf 'y\n' | bash "$UPDATE" >"$scratch/out" 2>"$scratch/err"
grep -Fq 'skipping workspace recreation without an interactive terminal' "$scratch/err"
test ! -s "$CALLS"
run_tty 0 $'\n\n'
grep -Fq 'deletes its local data; forwarding connections will be interrupted' "$scratch/out"
grep -Fq 'skipping temporary workspace probe' "$scratch/out"
test ! -s "$CALLS"
NAMES=tagged run_tty 0 $'\004'
test ! -s "$CALLS"

run_tty 0 $'y\n'
source "$root/lib/defaults.sh"
diff -u <(printf '%s\n' 'build ubuntu-24.04 --pull' "pull $B9R_DEFAULT_FORWARD_IMAGE" "revoke $TAGGED" 'rm relay' "rm $TAGGED" \
    'create tagged ubuntu-24.04' "start $NEW" "issue $NEW" 'restore relay') "$CALLS"
grep -Fq 'skipping temporary workspace probe' "$scratch/out"

NAMES=tagged FAIL_TAGGED_BUILD=yes run_tty 1 $'y\n'
diff -u <(printf '%s\n' 'build ubuntu-24.04 --pull') "$CALLS"
NAMES=tagged FAIL_PULL=yes run_tty 1 $'y\n'
diff -u <(printf '%s\n' 'build ubuntu-24.04 --pull' "pull $B9R_DEFAULT_FORWARD_IMAGE") "$CALLS"
NAMES=tagged FAIL_RESTORE=yes run_tty 1 $'y\n'
grep -Fq 'could not restore forwarding 8080:tagged:8081' "$scratch/out"
NAMES=tagged FAIL_REVOKE=yes run_tty 1 $'y\n'
diff -u <(printf '%s\n' 'build ubuntu-24.04 --pull' "pull $B9R_DEFAULT_FORWARD_IMAGE" "revoke $TAGGED") "$CALLS"
NAMES=tagged CHANGE_DURING_BUILD=yes run_tty 1 $'y\n'
diff -u <(printf '%s\n' 'build ubuntu-24.04 --pull') "$CALLS"
grep -Fq 'changed since confirmation' "$scratch/out"
NAMES=tagged RELAY_TARGET=$NEW run_tty 1 $'y\n'
grep -Fq 'stale forwarding rules reference tagged' "$scratch/out"
test ! -s "$CALLS"
NAMES=tagged FAIL_CREATE=yes run_tty 1 $'y\n'
diff -u <(printf '%s\n' 'build ubuntu-24.04 --pull' "pull $B9R_DEFAULT_FORWARD_IMAGE" "revoke $TAGGED" 'rm relay' "rm $TAGGED" \
    'create tagged ubuntu-24.04') "$CALLS"
grep -Fq 'retry with b9r create ubuntu-24.04 as tagged' "$scratch/out"

NAMES=legacy run_tty 1 $'y\n'
grep -Fq 'has no recorded image; recreate it with b9r create before updating' "$scratch/out"
if grep -Fq 'Available image IDs' "$scratch/out"; then exit 1; fi
test ! -s "$CALLS"
NAMES=tagged RECIPE=removed-image run_tty 1 $'y\n'
grep -Fq 'unknown workspace image' "$scratch/out"
test ! -s "$CALLS"
NAMES=foreign run_tty 1 ''
grep -Fq 'not a b9r-managed environment' "$scratch/out"
test ! -s "$CALLS"

B9R_ENGINE=podman NAMES=tagged run_tty 0 $'y\n'
diff -u <(printf '%s\n' 'build ubuntu-24.04 --pull=always' "rm $TAGGED" 'create tagged ubuntu-24.04' "start $NEW") "$CALLS"
echo 'Workspace update confirmation, rebuild, and ownership checks passed.'
