#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
trap 'printf "Bootstrap fixture failed on line %s\n" "$LINENO" >&2; tail -n 40 "$scratch/output" >&2' ERR
export INSTALLER="$root/install.sh" HOME="$scratch/home dir" SHELL=/bin/bash
export CALLS="$scratch/calls" REAL_GIT
REAL_GIT=$(command -v git)
mkdir "$HOME" "$scratch/bin"
export PATH="$scratch/bin:$PATH" GIT_ALLOW_PROTOCOL=file B9R_NO_UPDATE_CHECK=1
export BASH_ENV="$scratch/bash-env"
cat >"$BASH_ENV" <<'STUB'
# Hide optional tools and simulate a missing prerequisite without altering the host.
command() {
    if [[ $# == 2 && $1 == -v ]]; then
        case "$2" in
            git) [[ ${MOCK_MISSING_GIT-} != yes ]] || return 1 ;;
            jq|docker|podman) return 1 ;;
        esac
    fi
    builtin command "$@"
}
STUB
cat >"$scratch/bin/git" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
if [[ $1 == clone ]]; then
    printf 'clone\n' >>"$CALLS"
    if [[ ${MOCK_CLONE_FAIL-} == yes ]]; then exit 42; fi
    if [[ ${MOCK_CLONE_DELAY-} == yes ]]; then sleep 1; fi
    "$REAL_GIT" "$@"
    if [[ ${MOCK_DESTINATION_CHANGE-} == yes ]]; then
        mkdir "$HOME/.baibysitter"
        printf 'operator data\n' >"$HOME/.baibysitter/keep"
    fi
    exit 0
fi
exec "$REAL_GIT" "$@"
STUB
chmod +x "$scratch/bin/git"
for tool in sudo apt-get docker podman jq; do
    printf '#!/usr/bin/env bash\nprintf "unexpected %%s\\n" "$0 $*" >>"$CALLS"\nexit 99\n' >"$scratch/bin/$tool"
    chmod +x "$scratch/bin/$tool"
done
upstream="$scratch/upstream"
"$REAL_GIT" init -q --initial-branch=main "$upstream"
mkdir "$upstream/modules"
touch "$upstream/modules/.fixture"
printf '#!/usr/bin/env bash\nprintf "unexpected CLI %%s\\n" "$*" >>"$CALLS"\nexit 43\n' >"$upstream/b9r"
chmod +x "$upstream/b9r"
"$REAL_GIT" -C "$upstream" add .
"$REAL_GIT" -C "$upstream" -c user.name=CI -c user.email=ci@example.invalid commit -qm initial
printf 'full history\n' >"$upstream/history"
"$REAL_GIT" -C "$upstream" add .
"$REAL_GIT" -C "$upstream" -c user.name=CI -c user.email=ci@example.invalid commit -qm second
"$REAL_GIT" -C "$upstream" branch task/fixture
"$REAL_GIT" config --global "url.file://$upstream.insteadOf" https://github.com/praml-dev/baibysitter.git

# No arguments. Rejecting invalid input must precede checkout/home mutation.
unchanged() {
    test ! -e "$HOME/.baibysitter"
    test ! -e "$HOME/.local"
    test ! -e "$HOME/.bashrc"
    test ! -e "$HOME/.b9r-install.lock"
    test ! -e "$CALLS"
}
if MOCK_MISSING_GIT=yes bash -s <"$INSTALLER" >"$scratch/output" 2>&1; then exit 1; fi
grep -Fq 'Install Git and rerun' "$scratch/output"
unchanged
for branch in ../bad --option foo..bar ''; do
    if bash -s -- --branch "$branch" <"$INSTALLER" >"$scratch/output" 2>&1; then exit 1; fi
    unchanged
done
if bash -s -- --branch <"$INSTALLER" >"$scratch/output" 2>&1; then exit 1; fi
unchanged
# A download ending within the function never reaches its final invocation.
head -n -3 "$INSTALLER" | bash >"$scratch/output" 2>&1 && exit 1
unchanged

mkdir -p "$HOME/.local/bin"
touch "$HOME/.local/bin/b9r"
if bash -s <"$INSTALLER" >"$scratch/output" 2>&1; then exit 1; fi
grep -Fq 'already exists' "$scratch/output"
test ! -e "$CALLS"
rm -rf -- "$HOME/.local"
printf 'conflict\n' >"$HOME/.local"
if bash -s <"$INSTALLER" >"$scratch/output" 2>&1; then exit 1; fi
grep -Fq 'not a writable directory' "$scratch/output"
rm -- "$HOME/.local"
unchanged

if MOCK_CLONE_FAIL=yes bash -s <"$INSTALLER" >"$scratch/output" 2>&1; then exit 1; fi
test ! -e "$HOME/.baibysitter"
test -z "$(find "$HOME" -maxdepth 1 -name '.baibysitter-install.*' -print)"
rm -- "$CALLS"

# Piped, noninteractive bootstrap succeeds without invoking setup, packages, or jq.
bash -s <"$INSTALLER" >"$scratch/output" 2>&1
grep -Fq 'Host setup has not run' "$scratch/output"
grep -Fq "$(printf '%q setup' "$HOME/.baibysitter/b9r")" "$scratch/output"
diff -u <(printf 'clone\n') "$CALLS"
test ! -e "$HOME/.local"
test ! -e "$HOME/.bashrc"
test "$("$REAL_GIT" -C "$HOME/.baibysitter" rev-parse --is-shallow-repository)" = false
test "$("$REAL_GIT" -C "$HOME/.baibysitter" rev-list --count HEAD)" = 2

# Retry is not an implicit update, even with local edits and newer upstream commits.
head=$("$REAL_GIT" -C "$HOME/.baibysitter" rev-parse HEAD)
printf '# local edit\n' >>"$HOME/.baibysitter/b9r"
printf 'keep\n' >"$HOME/.baibysitter/config.sh"
printf 'new\n' >"$upstream/new"
"$REAL_GIT" -C "$upstream" add .
"$REAL_GIT" -C "$upstream" -c user.name=CI -c user.email=ci@example.invalid commit -qm third
bash -s <"$INSTALLER" >"$scratch/output" 2>&1
test "$("$REAL_GIT" -C "$HOME/.baibysitter" rev-parse HEAD)" = "$head"
grep -Fxq '# local edit' "$HOME/.baibysitter/b9r"
grep -Fxq keep "$HOME/.baibysitter/config.sh"
diff -u <(printf 'clone\n') "$CALLS"
grep -Fq 'nothing was updated' "$scratch/output"
mkdir -p "$HOME/.local/bin"
ln -s "$HOME/.baibysitter/b9r" "$HOME/.local/bin/b9r"
bash -s <"$INSTALLER" >"$scratch/output" 2>&1
test "$(readlink "$HOME/.local/bin/b9r")" = "$HOME/.baibysitter/b9r"
test ! -e "$HOME/.bashrc"
diff -u <(printf 'clone\n') "$CALLS"

if bash -s -- --branch task/fixture <"$INSTALLER" >"$scratch/output" 2>&1; then exit 1; fi
grep -Fq 'another branch' "$scratch/output"
"$REAL_GIT" -C "$HOME/.baibysitter" remote set-url origin git@example.invalid:foreign/repo.git
if bash -s <"$INSTALLER" >"$scratch/output" 2>&1; then exit 1; fi
grep -Fq 'not a full baibysitter checkout' "$scratch/output"
grep -Fxq keep "$HOME/.baibysitter/config.sh"
rm -rf -- "$HOME/.baibysitter"
ln -s "$upstream" "$HOME/.baibysitter"
if bash -s <"$INSTALLER" >"$scratch/output" 2>&1; then exit 1; fi
rm -- "$HOME/.baibysitter"
mkdir "$HOME/.baibysitter"
printf 'foreign data\n' >"$HOME/.baibysitter/keep"
if bash -s <"$INSTALLER" >"$scratch/output" 2>&1; then exit 1; fi
grep -Fxq 'foreign data' "$HOME/.baibysitter/keep"
rm -rf -- "$HOME/.baibysitter"

# A destination created while cloning is preserved, and staging is cleaned up.
if MOCK_DESTINATION_CHANGE=yes bash -s <"$INSTALLER" >"$scratch/output" 2>&1; then exit 1; fi
grep -Fxq 'operator data' "$HOME/.baibysitter/keep"
test -z "$(find "$HOME" -maxdepth 1 -name '.baibysitter-install.*' -print)"
rm -rf -- "$HOME/.baibysitter"

# Clone failure and invalid branches leave no staging directories behind.
if bash -s -- --branch missing <"$INSTALLER" >"$scratch/output" 2>&1; then exit 1; fi
test ! -e "$HOME/.baibysitter"
test -z "$(find "$HOME" -maxdepth 1 -name '.baibysitter-install.*' -print)"
: >"$CALLS"
MOCK_CLONE_DELAY=yes bash -s -- --branch task/fixture <"$INSTALLER" >"$scratch/concurrent-first" 2>&1 &
pid=$!
for (( attempt=0; attempt<100; attempt++ )); do
    [[ -s $CALLS ]] && break
    sleep 0.01
done
test -s "$CALLS"
bash -s -- --branch task/fixture <"$INSTALLER" >"$scratch/output" 2>&1
wait "$pid"
diff -u <(printf 'clone\n') "$CALLS"
test "$("$REAL_GIT" -C "$HOME/.baibysitter" symbolic-ref --short HEAD)" = task/fixture

echo 'Checkout-only bootstrap fixtures passed.'
