#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
export HOME="$scratch/home" ZDOTDIR="$scratch/home" SHELL=/bin/zsh LC_ALL=C TERM=xterm
export B9R_COMPLETION_PROBE="$scratch/probe-calls" PATH="$HOME/.local/bin:$PATH"
export B9R_ENGINE=invalid B9R_NO_UPDATE_CHECK=1
checkout="$HOME/.baibysitter"
mkdir -p "$checkout/modules" "$HOME/.local/bin"
cp -a "$root/b9r" "$root/lib" "$root/images" "$checkout/"
cp -p "$root/modules/"{create,llm-proxy,forward,rebuild,use} "$checkout/modules/"
ln -s "$checkout/b9r" "$HOME/.local/bin/b9r"
cat >"$checkout/lib/completion.sh" <<'STUB'
b9r_completion_workspaces() { printf '%s\n' alpha beta; }
STUB
cat >"$checkout/modules/probe" <<'STUB'
#!/usr/bin/env bash
if [[ ${1-} == --complete ]]; then
    shift
    index=$1
    shift
    [[ $index == 2 && $1 == one ]] && printf '%s\n' two three
    exit
fi
printf '%s\n' "$*" >>"$B9R_COMPLETION_PROBE.executed"
STUB
chmod +x "$checkout/modules/probe"
cat >"$HOME/.zshrc" <<'RC'
source "$HOME/.baibysitter/lib/b9r.zsh"
bindkey -e
unsetopt beep
PS1='zsh-fixture> '
b9r_capture_line() {
    printf '%s\n' "$BUFFER" >>"$B9R_COMPLETION_PROBE"
    BUFFER=
    CURSOR=0
}
zle -N b9r_capture_line
bindkey '^X^G' b9r_capture_line
RC
cd "$scratch"
touch fixture-filename
ln -s "$checkout/b9r" ./b9r
mkdir other
printf '#!/bin/sh\necho unexpected >>"$B9R_COMPLETION_PROBE.other"\n' >other/b9r
chmod +x other/b9r
printf '%s\n' \
    $'b9r cre\t\x18\x07' \
    $'b9r create debian-1\t\x18\x07' \
    $'b9r create debian-13-j\t\x18\x07' \
    $'b9r create "debian-13" --n\t\x18\x07' \
    $'b9r create fixture-file\t\x18\x07' \
    $'b9r probe one tw\t\x18\x07' \
    $'b9r probe fixture-file\t\x18\x07' \
    $'b9r forward 8080:al\t80\x18\x07' \
    $'b9r forward 8080:\tbe\t80\x18\x07' \
    $'b9r rebuild al\t\x18\x07' \
    $'./b9r create ubuntu-24\t\x18\x07' \
    $'./other/b9r cre\t\x18\x07' 'exit 0' |
    script -qefc 'zsh -d -i' /dev/null >"$scratch/terminal"
diff -u <(printf '%s\n' \
    'b9r create ' 'b9r create debian-13' 'b9r create debian-13-java-25 ' 'b9r create "debian-13" --name ' \
    'b9r create fixture-file' 'b9r probe one two ' 'b9r probe fixture-filename ' \
    'b9r forward 8080:alpha:80' 'b9r forward 8080:beta:80' 'b9r rebuild alpha ' './b9r create ubuntu-24.04 ' './other/b9r cre') \
    "$B9R_COMPLETION_PROBE" || { cat "$scratch/terminal" >&2; exit 1; }
test ! -e "$B9R_COMPLETION_PROBE.executed"
test ! -e "$B9R_COMPLETION_PROBE.other"
zsh -d -ic 'b9r use alpha && [[ $B9R_CURRENT_NAME == alpha ]] && b9r use help >/dev/null && [[ $B9R_CURRENT_NAME == alpha ]]' </dev/null
printf 'Zsh command completion checks passed.\n'
