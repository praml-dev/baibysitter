#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
trap 'printf "Workspace rebuild fixture failed on line %s\n" "$LINENO" >&2; tail -n 40 "$scratch/out" "$scratch/err" "$CALLS" >&2' ERR
mkdir -p "$scratch/bin" "$scratch/checkout/proxies/cliproxyapi" "$scratch/checkout/proxies/squid"
cp -a "$root/"{b9r,lib,images,modules,hooks} "$scratch/checkout/"
export B9R_ROOT="$scratch/checkout" PATH="$scratch/bin:$PATH" B9R_ENGINE=docker B9R_RUNTIME=runc B9R_CREATE_ARGS=--quiet
export B9R_NO_UPDATE_CHECK=1 CALLS="$scratch/calls" CLI="$scratch/checkout/b9r"
hint="$scratch/checkout/hooks/update/90-rebuild-suggestion"
printf -v TAGGED '%064d' 1
printf -v LEGACY '%064d' 2
printf -v PROBE '%064d' 3
printf -v NEW '%064d' 4
printf -v RELAY_ID '%064d' 5
printf -v SAME '%064d' 6
printf -v OTHER '%064d' 7
export TAGGED LEGACY PROBE NEW RELAY_ID SAME OTHER
export NAMES=$'tagged\nprobe'

cat >"$scratch/bin/docker" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
case "$1" in
    ps)
        if [[ ${NO_RELAYS-} == yes && $* == *dev.baibysitter.forward* ]]; then exit 0; fi
        case "$*" in
            *'--filter id='*)
                id_filter=
                for arg in "$@"; do [[ $arg == id=* ]] && id_filter=${arg#id=}; done
                if [[ $id_filter == "$TAGGED" && $NAMES == *tagged* ]]; then printf '%s\n' "$TAGGED"; fi ;;
            *'label=dev.baibysitter.managed=true'*'label=dev.baibysitter.image'*)
                [[ ${FAIL_LIST-} != yes ]] || exit 71
                while read -r name; do
                    case $name in tagged|same|other) printf '%s\n' "$name" ;; esac
                done <<<"$NAMES" ;;
            *dev.baibysitter.managed=true*) printf '%s\n' "$NAMES" ;;
            *'name=^/b9r-forward-'*) printf '%s\n' "$RELAY_ID" ;;
            *'{{.State}}'*) printf '%s b9r-forward-tcp-8080 tagged %s 8080 8081 running tcp\n' "$RELAY_ID" "${RELAY_TARGET-$TAGGED}" ;;
            *'{{.Label "dev.baibysitter.forward.target-port"}}'*) printf '%s tagged %s 8081\n' "$RELAY_ID" "${RELAY_TARGET-$TAGGED}" ;;
            *'{{.Label "dev.baibysitter.forward.workspace"}}'*) printf '%s tagged %s\n' "$RELAY_ID" "${RELAY_TARGET-$TAGGED}" ;;
            *) printf 'relay tagged %s\n' "${RELAY_TARGET-$TAGGED}" ;;
        esac ;;
    inspect)
        if [[ ${5-} == '{{.Id}}' ]]; then printf '%s\n' "$NEW"; exit 0; fi
        case "$*" in
            *'{{.State.Status}} {{index .Config.Labels "dev.baibysitter.forward"}}'*|*'{{.Image}}'*'{{.State.Status}}'*)
                if [[ -e $CALLS.relay-created ]]; then image=sha256:$NEW target=$NEW state=running; else image=sha256:$TAGGED target=$TAGGED; fi
                [[ -n ${state-} ]] || { if [[ -e $CALLS.relay-stopped ]]; then state=exited; else state=running; fi; }
                if [[ $* == *'{{.State.Status}} {{index .Config.Labels "dev.baibysitter.forward"}}'* && $* != *'{{.Image}}'* ]]; then
                    printf '%s true tcp tagged %s 8080 8081\n' "$state" "$target";
                else printf '%s %s %s true tcp tagged 8080 8081\n' "$image" "$target" "$state"; fi ;;
            *'{{.State.Status}}'*) if [[ -e $CALLS.relay-created ]]; then printf 'running\n'; elif [[ -e $CALLS.relay-stopped ]]; then printf 'exited\n'; else printf 'running\n'; fi ;;
            *'{{.Name}}'*) printf '/b9r-forward-tcp-8080\n' ;;
            *)
                case "${*: -1}" in
                    tagged)
                        id=$TAGGED
                        if [[ ${CHANGE_DURING_BUILD-} == yes ]] && grep -q '^build ' "$CALLS"; then id=$NEW; fi ;;
                    legacy) id=$LEGACY ;;
                    probe) id=$PROBE ;;
                    same) id=$SAME ;;
                    other) id=$OTHER ;;
                    foreign) printf '%s runc false\n' "$PROBE"; exit 0 ;;
                    *) exit 99 ;;
                esac
                printf '%s runc true\n' "$id"
                if [[ $* == *dev.baibysitter.image* ]]; then
                    case $id in
                        "$TAGGED"|"$SAME") printf '%s\n' "${RECIPE-ubuntu-24.04}" ;;
                        "$OTHER") printf 'debian-13\n' ;;
                    esac
                fi ;;
        esac ;;
    info) if [[ $* == *--format* ]]; then printf 'server\nrunc\n'; fi ;;
    image) printf 'Unexpected image lookup during workspace rebuild\n' >&2; exit 99 ;;
    rename) printf 'rename %s %s\n' "$2" "$3" >>"$CALLS" ;;
    stop) printf 'stop %s\n' "$2" >>"$CALLS"; : >"$CALLS.relay-stopped" ;;
    pull) printf 'pull %s\n' "$2" >>"$CALLS"; [[ ${FAIL_PULL-} != yes ]] ;;
    run)
        [[ $* == *'--name b9r-forward-tcp-8080'* && $* == *'dev.baibysitter.forward.target-port=8081'* ]]
        [[ $* == *"dev.baibysitter.forward.target=$NEW"* ]]
        printf 'restore relay\n' >>"$CALLS"
        : >"$CALLS.relay-created"
        [[ ${FAIL_RESTORE-} != yes ]] ;;
    network)
        [[ $2 == inspect ]]
        if [[ ${*: -1} == b9r-internet-bridge ]]; then
            printf '%s local bridge false egress\n' "$RELAY_ID"
        else
            printf '%s b9r-workspaces local bridge true false workspace true false isolated\n' "$NEW"
        fi ;;
    build)
        [[ $2 == --iidfile && $4 == --file && $6 == --quiet && ${*: -1} == "${5%/*/*}" ]]
        pull= epoch= no_cache=no
        for arg in "${@:7:$#-7}"; do
            case $arg in
                --pull|--pull=always) pull=$arg ;;
                --build-arg) ;;
                B9R_UPDATE_EPOCH=*) epoch=${arg#*=} ;;
                --no-cache) no_cache=yes ;;
                *) exit 99 ;;
            esac
        done
        [[ -n $pull && $epoch =~ ^[0-9]{19}$ && $no_cache == "${EXPECT_NO_CACHE-no}" ]]
        printf '%s\n' "$epoch" >>"$CALLS.epochs"
        recipe_dir=${5%/*}
        printf 'build %s %s\n' "${recipe_dir##*/}" "$pull" >>"$CALLS"
        [[ ${FAIL_RECIPE-} != "${recipe_dir##*/}" ]] || exit 19
        printf '%s\n' "$NEW" >"$3" ;;
    compose)
        if [[ $* == 'compose version --short' ]]; then printf '2.40.3\n'; exit 0; fi
        [[ $* == *' up --detach --no-deps --no-build --force-recreate workspace' ]]
        printf 'create %s %s\n' "$B9R_WS_NAME" "$B9R_WS_RECIPE" >>"$CALLS"
        [[ ! ( $B9R_WS_NAME == tagged && ${FAIL_CREATE-} == yes ) ]] || exit 33
        printf 'start %s\n' "$NEW" >>"$CALLS" ;;
    start) printf 'start %s\n' "$2" >>"$CALLS" ;;
    exec)
        if [[ ${*: -2} == '/usr/local/bin/b9r-dind status' ]]; then printf 'ready\n'; fi ;;
    rm) [[ $2 == --force ]]; printf 'rm %s\n' "$3" >>"$CALLS" ;;
    *) exit 99 ;;
esac
STUB
chmod +x "$scratch/bin/docker"
cat >"$scratch/checkout/proxies/cliproxyapi/proxy.sh" <<'STUB'
set -euo pipefail
printf '%s %s\n' "$1" "$3" >>"$CALLS"
[[ ! ( $1 == revoke && ${FAIL_REVOKE-} == yes ) ]]
STUB
cat >"$scratch/checkout/proxies/squid/proxy.sh" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
chmod +x "$scratch/checkout/proxies/squid/proxy.sh"
ln -s "$CLI" "$scratch/bin/b9r"

# Rebuild completion offers managed workspace names for each NAME position,
# filters prefixes through the Bash hook, and performs no rebuild operation.
NAMES=$'tagged\nsame\nother'
source "$root/lib/b9r.bash"
COMP_WORDS=(b9r rebuild sa)
COMP_CWORD=2
_b9r_complete b9r sa
test "${COMPREPLY[*]}" = same
COMP_WORDS=(b9r rebuild tagged '')
COMP_CWORD=3
_b9r_complete b9r ''
test "${COMPREPLY[*]}" = 'tagged same other'
test ! -s "$CALLS"

run_tty() {
    local expected=$1 answers=$2 status=0 quoted
    shift 2
    printf -v quoted ' %q' "$@"
    : >"$CALLS"
    rm -f "$CALLS.relay-created" "$CALLS.relay-stopped" "$CALLS.epochs"
    printf '%s' "$answers" | timeout 15s script -qefc "exec \"\$CLI\" rebuild$quoted" /dev/null >"$scratch/out" 2>"$scratch/err" || status=$?
    if [[ $status != "$expected" ]]; then
        printf 'Expected status %s, got %s\nstdout:\n' "$expected" "$status" >&2
        cat "$scratch/out" "$scratch/err" "$CALLS" >&2
        return 1
    fi
}

: >"$CALLS"
NAMES=$'tagged\nprobe\nsame\nlegacy' "$hint" </dev/null >"$scratch/out" 2>"$scratch/err"
diff -u <(printf 'To rebuild workspaces, run:\n  b9r rebuild tagged same\n') "$scratch/out"
test ! -s "$CALLS"
test ! -s "$scratch/err"
NAMES=probe "$hint" </dev/null >"$scratch/out" 2>"$scratch/err"
test ! -s "$scratch/out"
FAIL_LIST=yes "$hint" </dev/null >"$scratch/out" 2>"$scratch/err"
test ! -s "$scratch/out"
test ! -s "$scratch/err"

if printf 'y\n' | "$CLI" rebuild tagged >"$scratch/out" 2>"$scratch/err"; then exit 1; fi
grep -Fq 'rebuilding workspaces requires an interactive terminal' "$scratch/err"
test ! -s "$CALLS"
run_tty 0 $'\n' tagged same
grep -Fq 'deletes local workspace data and interrupts forwarding connections' "$scratch/out"
test ! -s "$CALLS"
run_tty 0 $'\004' tagged
test ! -s "$CALLS"

run_tty 0 $'y\n' tagged
source "$root/lib/defaults.sh"
stage_name="b9r-forward-staged-tcp-8080-running-${RELAY_ID:0:12}"
diff -u <(printf '%s\n' 'build ubuntu-24.04 --pull' "pull $B9R_DEFAULT_FORWARD_IMAGE" "revoke $TAGGED" "rm $TAGGED" \
    'create tagged ubuntu-24.04' "start $NEW" "issue $NEW" "rename $RELAY_ID $stage_name" "stop $stage_name" 'restore relay' "rm $RELAY_ID") "$CALLS"

EXPECT_NO_CACHE=yes B9R_CREATE_ARGS='--quiet --no-cache' run_tty 0 $'y\n' tagged
test "$(wc -l <"$CALLS.epochs")" = 1

FAIL_RECIPE=ubuntu-24.04 run_tty 1 $'y\n' tagged
diff -u <(printf '%s\n' 'build ubuntu-24.04 --pull') "$CALLS"
FAIL_PULL=yes run_tty 1 $'y\n' tagged
diff -u <(printf '%s\n' 'build ubuntu-24.04 --pull' "pull $B9R_DEFAULT_FORWARD_IMAGE") "$CALLS"
FAIL_RESTORE=yes run_tty 1 $'y\n' tagged
grep -Fq 'could not restore forwarding 8080:tagged:8081' "$scratch/out"
FAIL_REVOKE=yes run_tty 0 $'y\n' tagged
grep -Fq 'warning: could not revoke the inference key for tagged' "$scratch/out"
diff -u <(printf '%s\n' 'build ubuntu-24.04 --pull' "pull $B9R_DEFAULT_FORWARD_IMAGE" "revoke $TAGGED" "rm $TAGGED" \
    'create tagged ubuntu-24.04' "start $NEW" "issue $NEW" "rename $RELAY_ID $stage_name" "stop $stage_name" 'restore relay' "rm $RELAY_ID") "$CALLS"
: >"$CALLS"
FAIL_REVOKE=yes "$CLI" rm --name tagged >"$scratch/out" 2>"$scratch/err"
grep -Fq 'warning: could not revoke the inference key for tagged' "$scratch/err"
diff -u <(printf '%s\n' "revoke $TAGGED" "rm $RELAY_ID" "rm $TAGGED") "$CALLS"
CHANGE_DURING_BUILD=yes run_tty 1 $'y\n' tagged
diff -u <(printf '%s\n' 'build ubuntu-24.04 --pull') "$CALLS"
grep -Fq 'changed since confirmation' "$scratch/out"
RELAY_TARGET=$NEW run_tty 0 $'y\n' tagged
grep -Fq 'restore relay' "$CALLS"
FAIL_CREATE=yes run_tty 1 $'y\n' tagged
diff -u <(printf '%s\n' 'build ubuntu-24.04 --pull' "pull $B9R_DEFAULT_FORWARD_IMAGE" "revoke $TAGGED" "rm $TAGGED" \
    'create tagged ubuntu-24.04') "$CALLS"
grep -Fq 'retry with b9r create ubuntu-24.04 as tagged' "$scratch/out"

for name in legacy probe; do
    run_tty 1 '' tagged "$name"
    grep -Fq 'has no recorded image' "$scratch/out"
    test ! -s "$CALLS"
done
RECIPE=removed-image run_tty 2 '' tagged
grep -Fq 'unknown workspace image' "$scratch/out"
test ! -s "$CALLS"
run_tty 1 '' tagged foreign
grep -Fq 'not a b9r-managed environment' "$scratch/out"
test ! -s "$CALLS"

NO_RELAYS=yes run_tty 0 $'y\n' tagged other same tagged
test "$(grep -Fc 'Delete and rebuild these workspaces? (y/N)' "$scratch/out")" = 1
diff -u <(printf '%s\n' 'build ubuntu-24.04 --pull' 'build debian-13 --pull' \
    "revoke $TAGGED" "rm $TAGGED" 'create tagged ubuntu-24.04' "start $NEW" "issue $NEW" \
    "revoke $OTHER" "rm $OTHER" 'create other debian-13' "start $NEW" "issue $NEW" \
    "revoke $SAME" "rm $SAME" 'create same ubuntu-24.04' "start $NEW" "issue $NEW") "$CALLS"
test "$(wc -l <"$CALLS.epochs")" = 2
test "$(sort -u "$CALLS.epochs" | wc -l)" = 1
NO_RELAYS=yes FAIL_RECIPE=debian-13 run_tty 1 $'y\n' tagged other same
diff -u <(printf '%s\n' 'build ubuntu-24.04 --pull' 'build debian-13 --pull') "$CALLS"
grep -Fq 'no workspaces were replaced' "$scratch/out"
echo 'Workspace rebuild confirmation, batch builds, forwarding, and ownership checks passed.'
