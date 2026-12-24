#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
export HOME="$scratch/home" SHELL=/bin/bash LC_ALL=C TERM=dumb
export INPUTRC="$scratch/inputrc" B9R_COMPLETION_PROBE="$scratch/probe-calls"
export PATH="$HOME/.local/bin:$PATH"
# Command discovery must work even when no backend can be selected.
export B9R_ENGINE=invalid
checkout="$HOME/.baibysitter"
mkdir -p "$checkout/modules"
cp -a "$root/b9r" "$root/lib" "$root/images" "$checkout/"
mkdir "$checkout/images/fixture-image"
printf 'FROM scratch\n' >"$checkout/images/fixture-image/Dockerfile"
cp -p "$root/modules/"{create,llm-proxy} "$checkout/modules/"

cat >"$checkout/modules/probe" <<'STUB'
#!/usr/bin/env bash
if [[ ${1-} == --complete ]]; then
    shift
    index=$1
    shift
    [[ $index == 2 && $1 == one ]] && printf '%s\n' two three
    exit
fi
printf '%s\n' "$*" >>"$B9R_COMPLETION_PROBE"
STUB
chmod +x "$checkout/modules/probe"
ln -s probe "$checkout/modules/alias-probe"
cp -p "$checkout/modules/probe" "$checkout/modules/bad_name"
cp -p "$checkout/modules/probe" "$checkout/modules/update"
touch "$checkout/modules/non-executable"

# Use the same startup hook and command link as an installed regular user.
# setup intentionally rejects root; in that case, simulate the two files.
if (( EUID != 0 )); then
    (
        root="$checkout"
        source "$checkout/lib/host-setup.sh"
        setup_install_command
    )
else
    mkdir -p "$HOME/.local/bin"
    ln -s "$checkout/b9r" "$HOME/.local/bin/b9r"
    printf '%s\n' 'source "$HOME/.baibysitter/lib/b9r.bash"' >"$HOME/.bashrc"
fi

commands=$(b9r --commands)
diff -u <(printf '%s\n' help list update create llm-proxy probe) - <<<"$commands"
if b9r --commands extra >"$scratch/out" 2>"$scratch/err"; then exit 1; fi
test ! -s "$scratch/out"
grep -Fxq 'Usage: b9r --commands' "$scratch/err"

source "$HOME/.bashrc"
if complete -p b9r >/dev/null 2>&1; then exit 1; fi
COMP_CWORD=1
_b9r_complete b9r ''
test "$(printf '%s\n' "${COMPREPLY[@]}")" = "$commands"
_b9r_complete b9r l
test "${COMPREPLY[*]}" = 'list llm-proxy'
_b9r_complete b9r 'l*'
test "${#COMPREPLY[@]}" = 0
COMP_WORDS=(b9r probe one tw)
COMP_CWORD=3
_b9r_complete b9r tw
test "${COMPREPLY[*]}" = two
COMP_WORDS=(b9r probe one '')
COMP_CWORD=3
_b9r_complete b9r ''
test "${COMPREPLY[*]}" = 'two three'
test ! -e "$B9R_COMPLETION_PROBE"

# Real Readline completion: list at the empty prefix, insert an unambiguous
# command, and leave Bash's filename completion alone for later arguments.
printf '%s\n' 'set show-all-if-ambiguous on' 'set completion-display-width 80' >"$INPUTRC"
cd "$scratch"
touch fixture-filename
# An explicit path to the configured executable works; a different executable
# is never queried by the completion hook.
ln -s "$checkout/b9r" ./b9r
mkdir "$scratch/other"
export B9R_COMPLETION_OTHER="$scratch/other.calls"
cat >"$scratch/other/b9r" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$B9R_COMPLETION_OTHER"
STUB
chmod +x "$scratch/other/b9r"
printf '%s\n' $'b9r \t' $'b9r llm\thelp' $'b9r probe fixture-file\t' \
    $'b9r create fixture-i\t' $'b9r create debian-1\t' $'b9r create debian-13 --n\t' \
    $'./b9r create debian-1\t' $'./b9r create debian-13 --n\t' \
    $'b9r create fixture-file\t' $'b9r create debian-13 fixture-file\t' 'exit 0' |
    script -qefc 'bash --noprofile --rcfile "$HOME/.bashrc" -i' /dev/null >"$scratch/terminal"
# The completion menu is tabular; ordinary help prints each module on its own line.
grep -Eq '(^|[[:blank:]])create[[:blank:]]+[a-z]' "$scratch/terminal" || {
    cat "$scratch/terminal" >&2
    exit 1
}
grep -Fq 'Usage: b9r llm-proxy setup' "$scratch/terminal"
# These lines include the text inserted by Readline, not echoed input.
for completed in 'b9r create fixture-image ' 'b9r create debian-13 ' \
    'b9r create debian-13 --name ' './b9r create debian-13 ' \
    './b9r create debian-13 --name '; do
    grep -Fq "$completed" "$scratch/terminal" || {
        cat "$scratch/terminal" >&2
        exit 1
    }
done
if grep -Eq 'b9r create (debian-13 )?fixture-filename' "$scratch/terminal"; then
    cat "$scratch/terminal" >&2
    exit 1
fi
diff -u <(printf '%s\n' fixture-filename) "$B9R_COMPLETION_PROBE"

# Run the real forward completion provider with a fixed workspace list.
# Capture the Readline buffer without ever running a forwarding command.
cp -p "$root/modules/forward" "$checkout/modules/"
cat >"$checkout/lib/completion.sh" <<'STUB'
b9r_completion_workspaces() { printf '%s\n' alpha beta; }
STUB
cat >>"$HOME/.bashrc" <<'PROBE'
b9r_capture_line() {
    printf '%s\n' "$READLINE_LINE" >>"$B9R_COMPLETION_PROBE"
    READLINE_LINE=
    READLINE_POINT=0
}
bind -x '"\C-x\C-g": b9r_capture_line'
PROBE
printf '%s\n' $'b9r forward 8080:al\t\x18\x07' \
    $'b9r forward 8080:al\t80\x18\x07' \
    $'b9r forward 8080:\tbe\t80\x18\x07' \
    $'./b9r forward 8080:al\t80\x18\x07' 'exit 0' |
    script -qefc 'bash --noprofile --rcfile "$HOME/.bashrc" -i' /dev/null >"$scratch/forward-terminal"
diff -u <(printf '%s\n' fixture-filename \
    'b9r forward 8080:alpha:' 'b9r forward 8080:alpha:80' 'b9r forward 8080:beta:80' \
    './b9r forward 8080:alpha:80') \
    "$B9R_COMPLETION_PROBE"

# Readline retains the quotes in its completion tokens. Complete the next
# argument without changing the quoted image or executing workspace creation.
: >"$B9R_COMPLETION_PROBE"
printf '%s\n' $'b9r create "debian-13" --n\t\x18\x07' \
    $'b9r create --no-c\tdebian-1\t--n\t\x18\x07' \
    $'b9r create \'debian-13\' a\t\x18\x07' \
    $'b9r create "ubuntu-24.04" --n\t\x18\x07' \
    $'b9r create "debian:13" --n\t\x18\x07' \
    $'./other/b9r cre\t\x18\x07' \
    $'./other/b9r create debi\t\x18\x07' 'exit 0' |
    script -qefc 'bash --noprofile --rcfile "$HOME/.bashrc" -i' /dev/null >"$scratch/quoted-create-terminal"
diff -u <(printf '%s\n' 'b9r create "debian-13" --name ' 'b9r create --no-cache debian-13 --name ' "b9r create 'debian-13' as " \
    'b9r create "ubuntu-24.04" --name ' 'b9r create "debian:13" --n' \
    './other/b9r cre' './other/b9r create debi') "$B9R_COMPLETION_PROBE"
test ! -e "$B9R_COMPLETION_OTHER"

# Live workspace suggestions use a read-only list behind a hard time bound.
mkdir -p "$scratch/bin"
cat >"$scratch/bin/b9r" <<'STUB'
#!/usr/bin/env bash
case ${B9R_COMPLETION_LIST_MODE-} in
    hang) sleep 3 ;;
    fail) exit 1 ;;
    *) [[ ${1-} == list ]] && printf '%s\n' alpha beta ;;
esac
STUB
chmod +x "$scratch/bin/b9r"
PATH="$scratch/bin:$PATH"
export PATH
source "$root/lib/completion.sh"
test "$(b9r_completion_workspaces)" = $'alpha\nbeta'
export B9R_COMPLETION_LIST_MODE=fail
test -z "$(b9r_completion_workspaces)"
export B9R_COMPLETION_LIST_MODE=hang
started=$SECONDS
test -z "$(b9r_completion_workspaces)"
test $((SECONDS - started)) -le 2
printf 'Bash command completion checks passed.\n'
