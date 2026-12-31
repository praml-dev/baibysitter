#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
trap 'printf "Workspace rebuild fixture failed on line %s\n" "$LINENO" >&2; tail -n 40 "$scratch/out" "$scratch/err" "$CALLS" >&2' ERR
mkdir -p "$scratch/bin" "$scratch/checkout/proxies/cliproxyapi" "$scratch/checkout/proxies/squid" "$scratch/checkout/proxies/git"
cp -a "$root/"{b9r,lib,images,modules,hooks} "$scratch/checkout/"
cp -a "$root/proxies/forward" "$scratch/checkout/proxies/"
export B9R_ROOT="$scratch/checkout" PATH="$scratch/bin:$PATH" B9R_ENGINE=docker B9R_RUNTIME=runc B9R_CREATE_ARGS=--quiet
export B9R_NO_UPDATE_CHECK=1 CALLS="$scratch/calls" CLI="$scratch/checkout/b9r"
hint="$scratch/checkout/hooks/update/90-rebuild-suggestion"
printf -v TAGGED '%064d' 1
printf -v LEGACY '%064d' 2
printf -v PROBE '%064d' 3
printf -v NEW '%064d' 4
printf -v SAME '%064d' 6
printf -v OTHER '%064d' 7
export TAGGED LEGACY PROBE NEW SAME OTHER
export NAMES=$'tagged\nprobe'

cat >"$scratch/bin/docker" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
case "$1" in
    ps)
        case "$*" in
            *'--filter id='*)
                id_filter=
                for arg in "$@"; do [[ $arg == id=* ]] && id_filter=${arg#id=}; done
                if [[ $id_filter == "$TAGGED" && $NAMES == *tagged* ]]; then printf '%s\n' "$TAGGED"; fi ;;
            *'label=dev.baibysitter.forward.protocol=tcp'*)
                if [[ -n ${MOCK_FORWARD_RELAY-} ]]; then
                    printf '%s tagged 8080 8081 running\n' "$MOCK_FORWARD_RELAY"
                fi ;;
            *'label=dev.baibysitter.managed=true'*'label=dev.baibysitter.image'*)
                [[ ${FAIL_LIST-} != yes ]] || exit 71
                while read -r name; do
                    case $name in tagged|same|other) printf '%s\n' "$name" ;; esac
                done <<<"$NAMES" ;;
            *dev.baibysitter.managed=true*) printf '%s\n' "$NAMES" ;;
            *) : ;;
        esac ;;
    inspect)
        if [[ ${5-} == '{{.Id}}' ]]; then printf '%s\n' "$NEW"; exit 0; fi
        if [[ -n ${MOCK_FORWARD_RELAY-} && ${*: -1} == "$MOCK_FORWARD_RELAY" ]]; then
            printf 'docker.io/alpine/socat:1.8.1.3 true tcp tagged 8080 8081 b9r-forward-tcp-8080 relay\n'
            exit 0
        fi
        case "$*" in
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
    pull) printf 'pull %s\n' "$2" >>"$CALLS"; [[ ${FAIL_PULL-} != yes ]] ;;
    network)
        [[ $2 == inspect ]]
        [[ ${*: -1} == b9r-workspaces ]]
        printf '%s b9r-workspaces local bridge true false workspace true false isolated\n' "$NEW" ;;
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
        if [[ $* == *' --project-name b9r-forward-tcp-8080 '*' rm --force --stop relay' ]]; then
            printf 'remove forward %s\n' "$B9R_FORWARD_HOST_PORT" >>"$CALLS"
            [[ ${FAIL_FORWARD_REMOVE-} != yes ]] || exit 47
            exit 0
        fi
        [[ $* == *' up --detach --no-deps --no-build --force-recreate workspace' ]]
        printf 'create %s %s\n' "$B9R_WS_NAME" "$B9R_WS_RECIPE" >>"$CALLS"
        [[ ! ( $B9R_WS_NAME == tagged && ${FAIL_CREATE-} == yes ) ]] || exit 33
        printf 'start %s\n' "$NEW" >>"$CALLS" ;;
    start) printf 'start %s\n' "$2" >>"$CALLS" ;;
    exec)
        if [[ ${*: -2} == '/usr/local/bin/b9r-workspace-helper status' ]]; then printf 'ready\n'; fi ;;
    rm)
        [[ $2 == --force ]]
        printf 'rm %s\n' "$3" >>"$CALLS"
        [[ ${FAIL_WORKSPACE_REMOVE-} != yes ]] || exit 46 ;;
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
printf 'exit 0\n' >"$scratch/checkout/proxies/git/proxy.sh"
printf 'exit 0\n' >"$scratch/checkout/proxies/git/build.sh"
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
    rm -f "$CALLS.epochs"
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
diff -u <(printf '%s\n' 'build ubuntu-24.04 --pull' "revoke $TAGGED" "rm $TAGGED" \
    'create tagged ubuntu-24.04' "start $NEW" "issue $NEW") "$CALLS"

EXPECT_NO_CACHE=yes B9R_CREATE_ARGS='--quiet --no-cache' run_tty 0 $'y\n' tagged
test "$(wc -l <"$CALLS.epochs")" = 1

FAIL_RECIPE=ubuntu-24.04 run_tty 1 $'y\n' tagged
diff -u <(printf '%s\n' 'build ubuntu-24.04 --pull') "$CALLS"
FAIL_REVOKE=yes run_tty 0 $'y\n' tagged
grep -Fq 'warning: could not revoke the inference key for tagged' "$scratch/out"
diff -u <(printf '%s\n' 'build ubuntu-24.04 --pull' "revoke $TAGGED" "rm $TAGGED" \
    'create tagged ubuntu-24.04' "start $NEW" "issue $NEW") "$CALLS"
: >"$CALLS"
FAIL_REVOKE=yes "$CLI" rm --name tagged >"$scratch/out" 2>"$scratch/err"
grep -Fq 'warning: could not revoke the inference key for tagged' "$scratch/err"
diff -u <(printf '%s\n' "revoke $TAGGED" "rm $TAGGED") "$CALLS"
CHANGE_DURING_BUILD=yes run_tty 1 $'y\n' tagged
diff -u <(printf '%s\n' 'build ubuntu-24.04 --pull') "$CALLS"
grep -Fq 'changed since confirmation' "$scratch/out"
FAIL_CREATE=yes run_tty 1 $'y\n' tagged
diff -u <(printf '%s\n' 'build ubuntu-24.04 --pull' "revoke $TAGGED" "rm $TAGGED" \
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

run_tty 0 $'y\n' tagged other same tagged
test "$(grep -Fc 'Delete and rebuild these workspaces? (y/N)' "$scratch/out")" = 1
diff -u <(printf '%s\n' 'build ubuntu-24.04 --pull' 'build debian-13 --pull' \
    "revoke $TAGGED" "rm $TAGGED" 'create tagged ubuntu-24.04' "start $NEW" "issue $NEW" \
    "revoke $OTHER" "rm $OTHER" 'create other debian-13' "start $NEW" "issue $NEW" \
    "revoke $SAME" "rm $SAME" 'create same ubuntu-24.04' "start $NEW" "issue $NEW") "$CALLS"
test "$(wc -l <"$CALLS.epochs")" = 2
test "$(sort -u "$CALLS.epochs" | wc -l)" = 1
FAIL_RECIPE=debian-13 run_tty 1 $'y\n' tagged other same
diff -u <(printf '%s\n' 'build ubuntu-24.04 --pull' 'build debian-13 --pull') "$CALLS"
grep -Fq 'no workspaces were replaced' "$scratch/out"
# Local hooks exercise all four phases using one symlinked implementation.
# Keep the lock in the caller, but never leak its FD into any hook.
hook_root="$B9R_ROOT/hooks/workspace"
mkdir -p "$hook_root/post-down" "$B9R_ROOT/hooks/scripts"
cat >"$B9R_ROOT/hooks/scripts/observe-workspace" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
[[ $# == 0 && $B9R_ENGINE == docker && $B9R_RUNTIME == runc ]]
for fd in /proc/$$/fd/*; do
    [[ ! $fd -ef $B9R_ROOT/lib ]]
done
if flock -n "$B9R_ROOT/lib" true; then
    echo 'workspace lock must remain held' >&2
    exit 1
fi
printf 'hook %s %s %s %s\n' "$B9R_HOOK_PHASE" "$B9R_WORKSPACE_MODE" "$B9R_WORKSPACE_NAME" "${B9R_WORKSPACE_ID:-none}" >>"$CALLS"
[[ ${FAIL_HOOK-} != "$B9R_HOOK_PHASE" ]]
STUB
chmod +x "$B9R_ROOT/hooks/scripts/observe-workspace"
for phase in pre-up post-up pre-down post-down; do
    ln -s ../../scripts/observe-workspace "$hook_root/$phase/05-observe"
done
# Managed forwarding must survive a rebuild even though it runs post-down.
printf -v MOCK_FORWARD_RELAY '%064d' 8
export MOCK_FORWARD_RELAY
run_tty 0 $'y\n' tagged
diff -u <(printf '%s\n' 'build ubuntu-24.04 --pull' \
    'hook workspace/pre-up rebuild tagged none' "hook workspace/pre-down rebuild tagged $TAGGED" \
    "revoke $TAGGED" "rm $TAGGED" "hook workspace/post-down rebuild tagged $TAGGED" \
    'create tagged ubuntu-24.04' "start $NEW" "hook workspace/post-up rebuild tagged $NEW" "issue $NEW") "$CALLS"

FAIL_HOOK=workspace/pre-up run_tty 1 $'y\n' tagged
diff -u <(printf '%s\n' 'build ubuntu-24.04 --pull' 'hook workspace/pre-up rebuild tagged none') "$CALLS"

FAIL_HOOK=workspace/post-up run_tty 1 $'y\n' tagged
grep -Fq 'workspace tagged was created, but a post-up hook failed' "$scratch/out"
! grep -Fq "rm $NEW" "$CALLS"
! grep -Fq "issue $NEW" "$CALLS"

: >"$CALLS"
if FAIL_HOOK=workspace/pre-down "$CLI" rm --name tagged >"$scratch/out" 2>"$scratch/err"; then exit 1; fi
grep -Fq 'workspace/pre-down hook 05-observe failed' "$scratch/err"
diff -u <(printf '%s\n' "hook workspace/pre-down rm tagged $TAGGED") "$CALLS"

: >"$CALLS"
if FAIL_WORKSPACE_REMOVE=yes "$CLI" rm --name tagged >"$scratch/out" 2>"$scratch/err"; then exit 1; fi
diff -u <(printf '%s\n' "hook workspace/pre-down rm tagged $TAGGED" "revoke $TAGGED" "rm $TAGGED") "$CALLS"
test ! -s "$scratch/out"

: >"$CALLS"
if FAIL_FORWARD_REMOVE=yes "$CLI" rm --name tagged >"$scratch/out" 2>"$scratch/err"; then exit 1; fi
diff -u <(printf '%s\n' "hook workspace/pre-down rm tagged $TAGGED" "revoke $TAGGED" "rm $TAGGED" \
    'remove forward 8080') "$CALLS"
grep -Fq 'workspace/post-down hook 00-forwarding failed' "$scratch/err"
grep -Fq 'workspace tagged was removed, but a post-down hook failed' "$scratch/err"
test ! -s "$scratch/out"

: >"$CALLS"
if FAIL_HOOK=workspace/post-down "$CLI" rm --name tagged >"$scratch/out" 2>"$scratch/err"; then exit 1; fi
diff -u <(printf '%s\n' "hook workspace/pre-down rm tagged $TAGGED" "revoke $TAGGED" "rm $TAGGED" \
    'remove forward 8080' "hook workspace/post-down rm tagged $TAGGED") "$CALLS"
grep -Fq 'workspace tagged was removed, but a post-down hook failed' "$scratch/err"
test ! -s "$scratch/out"

: >"$CALLS"
test "$("$CLI" rm --name tagged)" = tagged
diff -u <(printf '%s\n' "hook workspace/pre-down rm tagged $TAGGED" "revoke $TAGGED" "rm $TAGGED" \
    'remove forward 8080' "hook workspace/post-down rm tagged $TAGGED") "$CALLS"
echo 'Workspace rebuild confirmation, batch builds, and ownership checks passed.'
