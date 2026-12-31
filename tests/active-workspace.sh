#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
mkdir "$scratch/bin" "$scratch/checkout"
cp -a "$root/"{b9r,lib,modules,images,hooks,proxies} "$scratch/checkout/"
root="$scratch/checkout"
printf 'exit 0\n' >"$root/proxies/git/build.sh"
export HOME="$scratch/home" PATH="$scratch/bin:$root:$PATH"
export B9R_ENGINE=docker B9R_RUNTIME=runc B9R_NO_UPDATE_CHECK=1
export MOCK_CALLS="$scratch/calls" MOCK_ID=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
unset B9R_CURRENT_NAME B9R_SHELL_USE
cat >"$scratch/bin/docker" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$MOCK_CALLS"
case "$1" in
    build)
        if [[ $2 == --iidfile ]]; then printf '%s\n' "$MOCK_ID" >"$3"; else printf '%s\n' "$MOCK_ID"; fi ;;
    create) [[ ${MOCK_FAIL_CREATE-} != 1 ]] || exit 71; printf '%s\n' "$MOCK_ID" ;;
    image) : ;;
    inspect)
        if [[ $5 == '{{.Id}}' ]]; then printf '%s\n' "$MOCK_ID"; exit 0; fi
        printf '%s runc true\n' "$MOCK_ID"
        if [[ $* == *dev.baibysitter.shell-user* ]]; then printf 'fixture:1000:2000\n'; fi ;;
    exec)
        if [[ $2 == --interactive ]]; then exit "${MOCK_RUN_STATUS-0}"; fi
        if [[ $* == "exec --user 0 $MOCK_ID /usr/local/bin/b9r-workspace-helper status" ]]; then printf 'ready\n'; fi ;;
    rm) [[ ${MOCK_FAIL_RM-} != 1 ]] || exit 72 ;;
    ps) : ;;
    context) printf 'ssh://fixture\n' ;;
    network)
        if [[ ${2-} == inspect ]]; then
            case "${*: -1}" in
                b9r-workspaces) printf '%s b9r-workspaces local bridge true false workspace true false isolated\n' "$MOCK_ID" ;;
                b9r-internet-bridge) printf '%s local bridge false egress\n' "$MOCK_ID" ;;
                *) exit 1 ;;
            esac
        elif [[ ${2-} == ls || ${2-} == create ]]; then
            :
        else
            exit 99
        fi ;;
    compose)
        if [[ ${2-} == version ]]; then
            printf '2.40.3\n'
        else
            case "$*" in
                *' config --quiet'|*' up --detach --no-deps --wait --wait-timeout 30 squid') : ;;
                *' up --detach --no-deps --no-build --force-recreate workspace') [[ ${MOCK_FAIL_CREATE-} != 1 ]] ;;
                *) exit 99 ;;
            esac
        fi ;;
    info) if [[ $* == *--format* ]]; then printf 'server\nrunc\n'; fi ;;
    start|logs) : ;;
    *) exit 99 ;;
esac
STUB
chmod +x "$scratch/bin/docker"
export B9R_FIXTURE_ROOT="$root"
source "$root/lib/b9r.bash"

b9r use help | grep -q '^Usage: b9r use'
mkdir "$scratch/completion-bin-use"
cat >"$scratch/completion-bin-use/b9r" <<'STUB'
#!/usr/bin/env bash
[[ $1 == list ]] && printf 'one\ntwo\n'
STUB
chmod +x "$scratch/completion-bin-use/b9r"
completion_path=$PATH
PATH="$scratch/completion-bin-use:$PATH"
test "$("$root/b9r" use --complete 1 '')" = $'--\none\ntwo'
test "$("$root/b9r" use --complete 2 -- '')" = $'one\ntwo'
PATH=$completion_path
if b9r use 'bad name' >"$scratch/out" 2>&1; then exit 1; fi
if b9r use a >"$scratch/out" 2>&1; then exit 1; fi
grep -Fq 'invalid workspace hostname: a' "$scratch/out"
if "$root/b9r" use one >"$scratch/out" 2>&1; then exit 1; fi
grep -Fq 'requires the Bash or Zsh shell integration' "$scratch/out"
test ! -e "$MOCK_CALLS"
test "${B9R_CURRENT_NAME+set}" != set
if b9r run -- true >"$scratch/out" 2>&1; then exit 1; fi
grep -Fq 'no active workspace' "$scratch/out"
test ! -e "$MOCK_CALLS"

b9r use -- help
test "$B9R_CURRENT_NAME" = help
b9r use one
bash -c 'test "$B9R_CURRENT_NAME" = one; source "$B9R_FIXTURE_ROOT/lib/b9r.bash"; b9r use child; test "$B9R_CURRENT_NAME" = child'
test "$B9R_CURRENT_NAME" = one
test ! -e "$MOCK_CALLS"

b9r create debian-13 --name two >"$scratch/out"
grep -Fxq two "$scratch/out"
test "$B9R_CURRENT_NAME" = two
b9r create debian-13 as three >"$scratch/out"
test "$B9R_CURRENT_NAME" = three
if MOCK_FAIL_CREATE=1 b9r create debian-13 as fail >"$scratch/out" 2>&1; then exit 1; fi
test "$B9R_CURRENT_NAME" = three
b9r create help >"$scratch/out"
b9r create --images >"$scratch/out"
b9r create --complete 2 debian-13 '' >"$scratch/out"
test "$B9R_CURRENT_NAME" = three

: >"$MOCK_CALLS"
b9r shell
grep -q 'inspect --type container .* three$' "$MOCK_CALLS"
grep -Fxq "exec --interactive --user 0 --tty $MOCK_ID /usr/local/bin/b9r-workspace-helper shell fixture 1000 2000" "$MOCK_CALLS"
test "$("$root/b9r" shell --complete 1 '')" = $'--name\n--as'
mkdir "$scratch/completion-bin-shell"
cat >"$scratch/completion-bin-shell/b9r" <<'STUB'
#!/usr/bin/env bash
[[ $1 == list ]] && printf 'alpha\nbeta\n'
STUB
chmod +x "$scratch/completion-bin-shell/b9r"
completion_path=$PATH
PATH="$scratch/completion-bin-shell:$PATH"
test "$("$root/b9r" shell --complete 2 --name '')" = $'alpha\nbeta'
test -z "$("$root/b9r" shell --complete 2 --as '')"
PATH=$completion_path
: >"$MOCK_CALLS"
b9r run --name other -- true
grep -q 'inspect --type container .* other$' "$MOCK_CALLS"
test "$B9R_CURRENT_NAME" = three
: >"$MOCK_CALLS"
status=0
MOCK_RUN_STATUS=42 b9r run -- false || status=$?
test "$status" = 42
test "$("$root/b9r" run --complete 1 '')" = $'--name\n--as\n--tty\n--'
test -z "$("$root/b9r" run --complete 2 --as '')"
mkdir "$scratch/completion-bin-run"
cat >"$scratch/completion-bin-run/b9r" <<'STUB'
#!/usr/bin/env bash
[[ $1 == list ]] && printf 'alpha\nbeta\n'
STUB
chmod +x "$scratch/completion-bin-run/b9r"
completion_path=$PATH
PATH="$scratch/completion-bin-run:$PATH"
test "$("$root/b9r" run --complete 2 --name '')" = $'alpha\nbeta'
test -z "$("$root/b9r" run --complete 2 -- '')"
PATH=$completion_path
grep -q 'inspect --type container .* three$' "$MOCK_CALLS"

: >"$MOCK_CALLS"
if b9r rm </dev/null >"$scratch/out" 2>&1; then exit 1; fi
grep -Fq 'requires an interactive terminal' "$scratch/out"
test ! -s "$MOCK_CALLS"
test "$B9R_CURRENT_NAME" = three
b9r rm --name other >"$scratch/out"
grep -Fxq other "$scratch/out"
test "$("$root/b9r" rm --complete 1 '')" = --name
mkdir "$scratch/completion-bin-rm"
cat >"$scratch/completion-bin-rm/b9r" <<'STUB'
#!/usr/bin/env bash
[[ $1 == list ]] && printf 'alpha\nbeta\n'
STUB
chmod +x "$scratch/completion-bin-rm/b9r"
completion_path=$PATH
PATH="$scratch/completion-bin-rm:$PATH"
test "$("$root/b9r" rm --complete 2 --name '')" = $'alpha\nbeta'
PATH=$completion_path
test "$B9R_CURRENT_NAME" = three

export RM_FIXTURE="$scratch/rm-pty"
cat >"$RM_FIXTURE" <<'BASH'
set -euo pipefail
source "$B9R_FIXTURE_ROOT/lib/b9r.bash"
if b9r rm; then
    [[ $EXPECT_REMOVAL == yes && ${B9R_CURRENT_NAME+set} != set ]]
else
    [[ $EXPECT_REMOVAL == no && $B9R_CURRENT_NAME == three ]]
fi
BASH

: >"$MOCK_CALLS"
printf '\n' | EXPECT_REMOVAL=no script -qefc 'bash "$RM_FIXTURE"' /dev/null >"$scratch/out"
grep -Fq 'Delete three workspace? (y/N)' "$scratch/out"
test ! -s "$MOCK_CALLS"
printf 'n\n' | EXPECT_REMOVAL=no script -qefc 'bash "$RM_FIXTURE"' /dev/null >"$scratch/out"
test ! -s "$MOCK_CALLS"
printf 'y\n' | MOCK_FAIL_RM=1 EXPECT_REMOVAL=no script -qefc 'bash "$RM_FIXTURE"' /dev/null >"$scratch/out"
grep -Fxq "rm --force $MOCK_ID" "$MOCK_CALLS"
: >"$MOCK_CALLS"
printf 'Y\n' | EXPECT_REMOVAL=yes script -qefc 'bash "$RM_FIXTURE"' /dev/null >"$scratch/out"
grep -Fxq "rm --force $MOCK_ID" "$MOCK_CALLS"
test "$B9R_CURRENT_NAME" = three
printf 'Bash active workspace checks passed.\n'
