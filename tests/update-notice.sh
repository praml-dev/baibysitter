#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
export FIXTURE
FIXTURE=$(mktemp -d)
export HOME="$FIXTURE/home" XDG_CACHE_HOME="$FIXTURE/cache" SHELL=/bin/bash LC_ALL=C
export GIT_CONFIG_GLOBAL="$FIXTURE/gitconfig" GIT_CONFIG_NOSYSTEM=1 GIT_ALLOW_PROTOCOL=file
unset B9R_NO_UPDATE_CHECK
export CLI="$HOME/.local/bin/b9r" REAL_GIT
REAL_GIT=$(command -v git)
state="$XDG_CACHE_HOME/baibysitter/update-notice"
origin=https://github.com/praml-dev/baibysitter.git
upstream="$FIXTURE/upstream"
checkout="$HOME/.baibysitter"

# Wait for inherited locks rather than guessing how long a background fetch takes.
wait_checks() {
    local lock
    for lock in "$state"/*/lock; do
        if [[ -f $lock ]]; then flock -w 25 "$lock" true || return; fi
    done
}
cleanup() {
    rm -f -- "$FIXTURE/hold-fetch"
    wait_checks || :
    rm -rf -- "$FIXTURE"
}
trap cleanup EXIT
trap 'printf "Update notice test failed on line %s\n" "$LINENO" >&2' ERR

mkdir -p "$HOME/.local/bin" "$FIXTURE/bin" "$upstream/modules" "$upstream/lib"
cp "$root/b9r" "$upstream/"
cp "$root/lib/defaults.sh" "$root/lib/config.sh" "$root/lib/update-notice.sh" "$root/lib/hooks.sh" "$upstream/lib/"
cat >"$upstream/modules/probe" <<'PROBE'
#!/usr/bin/env bash
case ${1-} in
    --help|--list) exit 0 ;;
esac
printf 'module stdout\n'
exit 42
PROBE
chmod +x "$upstream/modules/probe"
git config --global user.name 'b9r tests'
git config --global user.email 'ci@example.invalid'
git config --global "url.file://$upstream.insteadOf" "$origin"
git init -q --initial-branch=main "$upstream"
git -C "$upstream" add .
git -C "$upstream" commit -qm 'installed baseline (not in changelog)'
git clone -q "$origin" "$checkout"
base=$(git -C "$checkout" rev-parse HEAD)
ln -s "$checkout/b9r" "$CLI"
printf 'sentinel FETCH_HEAD\n' >"$checkout/.git/FETCH_HEAD"

cat >"$FIXTURE/bin/git" <<'GIT'
#!/usr/bin/env bash
set -euo pipefail
for arg in "$@"; do
    if [[ $arg == --negotiation-tip=* ]]; then
        [[ $GIT_TERMINAL_PROMPT == 0 && $GIT_ASKPASS == /bin/false && $GIT_ALLOW_PROTOCOL == file ]]
        printf 'fetch\n' >>"$FIXTURE/checks"
        while [[ -e $FIXTURE/hold-fetch ]]; do sleep 0.05; done
        if [[ -e $FIXTURE/offline ]]; then
            printf 'simulated offline error\n' >&2
            exit 1
        fi
        break
    fi
done
exec "$REAL_GIT" "$@"
GIT
chmod +x "$FIXTURE/bin/git"
export PATH="$FIXTURE/bin:$PATH"
: >"$FIXTURE/checks"

pty() { timeout 8s script -qefc "$1" /dev/null </dev/null; }
probe() {
    local status=0
    pty 'exec "$CLI" probe' || status=$?
    [[ $status == 42 ]]
}
quiet_probe() {
    local output="$FIXTURE/${1:-output}"
    probe >"$output"
    diff -u <(printf 'module stdout\r\n') "$output"
}
check_count() { [[ $(wc -l <"$FIXTURE/checks") == "$1" ]]; }
wait_for_fetch() {
    local i
    for (( i = 0; i < 100; i++ )); do
        if check_count "$1"; then return; fi
        sleep 0.05
    done
    return 1
}

# First verify excluded invocations with a cold cache; a cooldown could mask a
# hook that ran where it wasn't supposed to.
status=0
"$CLI" probe </dev/null >"$FIXTURE/stdout" 2>"$FIXTURE/stderr" || status=$?
[[ $status == 42 && $(<"$FIXTURE/stdout") == 'module stdout' && ! -s $FIXTURE/stderr ]]
pty '"$CLI" probe > /dev/null; test $? = 42'
pty '"$CLI" probe </dev/null; test $? = 42' >/dev/null
pty '"$CLI" probe 2>/dev/null; test $? = 42' >/dev/null
for args in 'help' 'list' 'probe help' 'probe -h' 'probe --help' 'probe --list' 'update help'; do
    pty "exec \"\$CLI\" $args" >/dev/null
done
printf '# dirty\n' >>"$checkout/modules/probe"
if pty 'exec "$CLI" update' >"$FIXTURE/output"; then exit 1; fi
grep -Fq 'commit or stash your changes' "$FIXTURE/output"
git -C "$checkout" restore modules/probe
B9R_NO_UPDATE_CHECK=1 quiet_probe
git -C "$checkout" switch -q --detach
quiet_probe
git -C "$checkout" switch -q main
git -C "$checkout" remote set-url origin "$upstream"
quiet_probe
git -C "$checkout" remote set-url origin "$origin"
git -C "$checkout" config remote.origin.promisor true
quiet_probe
git -C "$checkout" config --unset remote.origin.promisor
XDG_CACHE_HOME="$checkout/cache" quiet_probe
[[ ! -e $checkout/cache ]]
pty '"$FIXTURE/upstream/b9r" probe; test $? = 42' >/dev/null
[[ ! -e $state ]]
check_count 0

# Exactly the two commits after the installed revision may be shown. The shell
# metacharacters and escape byte in the second subject are untrusted data.
git -C "$upstream" commit --allow-empty -qm 'First upstream change'
git -C "$upstream" commit --allow-empty -qm $'Second: $(echo not-executed) %s\033'
tip=$(git -C "$upstream" rev-parse HEAD)
touch "$FIXTURE/hold-fetch"
pids=()
for i in {1..6}; do
    quiet_probe "parallel-$i" & pids+=("$!")
done
for pid in "${pids[@]}"; do wait "$pid"; done
# All callers exited with the module status while the upstream fetch was held.
wait_for_fetch 1
rm "$FIXTURE/hold-fetch"
wait_checks
check_count 1
[[ $(<"$checkout/.git/FETCH_HEAD") == 'sentinel FETCH_HEAD' ]]
[[ $(git -C "$checkout" rev-parse HEAD) == "$base" ]]
if git -C "$checkout" cat-file -e "$tip^{commit}" 2>/dev/null; then exit 1; fi
attempts=("$state"/*/attempt)
[[ ${#attempts[@]} == 1 ]]
main_attempt=${attempts[0]}

# Another branch with the same HEAD has a separate cooldown, and must not
# consume or display the main branch's notice.
git -C "$checkout" switch -qc no-upstream
quiet_probe
wait_checks
check_count 2
quiet_probe
wait_checks
check_count 2
git -C "$checkout" switch -q main
B9R_NO_UPDATE_CHECK=1 quiet_probe
# A PTY for each stream lets us assert that the module's stdout is undisturbed.
export PROBE_STDOUT="$FIXTURE/stdout"
status=0
pty 'exec 3>&2; script -qefc '\''exec "$CLI" probe 2>&3 3>&-'\'' /dev/null >"$PROBE_STDOUT"' \
    >"$FIXTURE/stderr" || status=$?
[[ $status == 42 ]]
diff -u <(printf 'module stdout\r\n') "$FIXTURE/stdout"
diff -u <(printf '%s\n' 'b9r: Update available. Run b9r update to fast-forward:' \
    '  - Second: $(echo not-executed) %s' '  - First upstream change') "$FIXTURE/stderr"
touch -d '23 hours ago' "$main_attempt"
quiet_probe
wait_checks
check_count 2

# Due again: run a real manual update while the isolated fetch is held. The
# worker must not disturb that update or display the result for the old HEAD.
touch -d '24 hours ago' "$main_attempt"
touch "$FIXTURE/hold-fetch"
quiet_probe
wait_for_fetch 3
pty 'exec "$CLI" update' >"$FIXTURE/update-log"
[[ $(git -C "$checkout" rev-parse HEAD) == "$tip" ]]
cp "$checkout/.git/FETCH_HEAD" "$FIXTURE/manual-fetch-head"
rm "$FIXTURE/hold-fetch"
wait_checks
check_count 3
cmp "$checkout/.git/FETCH_HEAD" "$FIXTURE/manual-fetch-head"
quiet_probe
wait_checks
check_count 3

# Current, divergent and offline branches stay quiet; failures also cool down.
check_quiet_after_expiry() {
    touch -d '24 hours ago' "$main_attempt"
    quiet_probe
    wait_checks
    quiet_probe
    wait_checks
    check_count "$1"
}
check_quiet_after_expiry 4
git -C "$checkout" commit --allow-empty -qm 'local-only commit'
git -C "$upstream" commit --allow-empty -qm 'upstream-only commit'
check_quiet_after_expiry 5
before=$(git -C "$checkout" rev-parse HEAD)
if pty 'exec "$CLI" update' >"$FIXTURE/output"; then exit 1; fi
grep -Fq 'commits outside the upstream history' "$FIXTURE/output"
[[ $(git -C "$checkout" rev-parse HEAD) == "$before" ]]
touch "$FIXTURE/offline"
check_quiet_after_expiry 6
