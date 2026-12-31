#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
trap 'printf "Update fixture failed on line %s\n" "$LINENO" >&2; tail -n 25 "$scratch/out" "$scratch/err" "$CALLS" >&2' ERR
export LC_ALL=C HOME="$scratch/home" GIT_ALLOW_PROTOCOL=file GIT_CONFIG_NOSYSTEM=1
mkdir "$HOME"
upstream="$scratch/upstream"
checkout="$scratch/checkout"
export CALLS="$scratch/calls" LOCK="$checkout/.git/b9r-update.lock"
git init -q --initial-branch=main "$upstream"
git -C "$upstream" config user.name 'b9r CI'
git -C "$upstream" config user.email ci@example.invalid
mkdir -p "$upstream/modules" "$upstream/lib" "$upstream/hooks/update"
cp "$root/b9r" "$upstream/"
cp "$root/lib/defaults.sh" "$upstream/lib/"
cp "$root/lib/config.sh" "$root/lib/hooks.sh" "$upstream/lib/"
source "$root/lib/defaults.sh"
git config --global "url.file://$upstream.insteadOf" "$B9R_DEFAULT_BAIBYSITTER_GIT_URL"

fixture_hook() {
    local revision=$1 name=$2 file=$3
    printf '#!/usr/bin/env bash\nset -euo pipefail\nrevision=%s\nname=%s\n' "$revision" "$name" >"$file"
    cat >>"$file" <<'STUB'
printf '%s %s\n' "$name" "$revision" >>"$CALLS"
[[ ${B9R_ENGINE-} == docker && ${B9R_RUNTIME-} == runc ]] || exit 91
for fd in /proc/$$/fd/*; do
    if [[ $fd -ef $LOCK ]]; then exit 90; fi
done
case $name in
    llm-proxy) exec </dev/null; [[ $# == 0 && /dev/fd/0 -ef /dev/null ]] ;;
    workspaces) read -r input; [[ $input == 'workspace input' ]] ;;
esac
[[ ${FAIL_HOOK-} != "$name" ]]
STUB
    chmod +x "$file"
}
fixture_hook old llm-proxy "$upstream/hooks/update/10-llm-proxy"
fixture_hook old workspaces "$upstream/hooks/update/20-workspaces"
git -C "$upstream" add .
git -C "$upstream" commit -qm initial
git clone -q "$B9R_DEFAULT_BAIBYSITTER_GIT_URL" "$checkout"
printf '%s\n' 'export B9R_ENGINE=docker' 'export B9R_RUNTIME=runc' >"$checkout/config.sh"
# Refs added after cloning must be fetched before direct checkout.
git -C "$upstream" branch feat/git-proxy-create
git -C "$upstream" tag v1.0.0
fixture_hook new llm-proxy "$upstream/hooks/update/10-llm-proxy"
fixture_hook new workspaces "$upstream/hooks/update/20-workspaces"
git -C "$upstream" add hooks
git -C "$upstream" commit -qm updated

expect_update() {
    local expected=$1 status=0
    shift
    "$@" "$checkout/b9r" update >"$scratch/out" 2>"$scratch/err" <<<'workspace input' || status=$?
    [[ $status == "$expected" ]]
}

expect_target() {
    local expected=$1 target=$2 status=0
    shift 2
    "$@" "$checkout/b9r" update "$target" >"$scratch/out" 2>"$scratch/err" <<<'workspace input' || status=$?
    [[ $status == "$expected" ]]
}
printf '\n# local edit\n' >>"$checkout/b9r"
expect_update 1 env
grep -Fq 'commit or stash your changes' "$scratch/err"
test ! -e "$CALLS"
git -C "$checkout" restore b9r

printf '%s\n' 'export B9R_ENGINE=podman' 'export B9R_RUNTIME=runsc' >"$checkout/config.sh"
: >"$CALLS"
expect_update 2 env
test ! -s "$CALLS"
grep -Fq 'unsupported engine Podman' "$scratch/err"
printf '%s\n' 'export B9R_ENGINE=docker' 'export B9R_RUNTIME=runc' >"$checkout/config.sh"

expect_update 1 env FAIL_HOOK=llm-proxy
diff -u <(printf 'llm-proxy new\n') "$CALLS"
grep -Fq 'update hook 10-llm-proxy failed' "$scratch/err"
test "$(git -C "$checkout" rev-parse HEAD)" = "$(git -C "$upstream" rev-parse HEAD)"

: >"$CALLS"
expect_update 1 env FAIL_HOOK=workspaces
diff -u <(printf 'llm-proxy new\nworkspaces new\n') "$CALLS"
grep -Fq 'update hook 20-workspaces failed' "$scratch/err"
test "$(git -C "$checkout" rev-parse HEAD)" = "$(git -C "$upstream" rev-parse HEAD)"

: >"$CALLS"
expect_update 0 env
diff -u <(printf 'llm-proxy new\nworkspaces new\n') "$CALLS"

# Local hooks run in order alongside the tracked hooks.
fixture_hook hidden local "$checkout/hooks/update/.local"
fixture_hook untracked local "$checkout/hooks/update/15-local hook"
: >"$CALLS"
expect_update 0 env
diff -u <(printf 'local hidden\nllm-proxy new\nlocal untracked\nworkspaces new\n') "$CALLS"

# Non-executable entries are not silently filtered out.
printf '#!/usr/bin/env bash\n' >"$checkout/hooks/update/.00-not-executable"
: >"$CALLS"
expect_update 1 env
[[ ! -s $CALLS ]]
grep -Fq 'update hook .00-not-executable failed' "$scratch/err"
rm -- "$checkout/hooks/update/.00-not-executable"

# An update can remove the directory once the last local hook is removed.
rm -- "$checkout/hooks/update/.local" "$checkout/hooks/update/15-local hook"
git -C "$upstream" rm -q hooks/update/10-llm-proxy hooks/update/20-workspaces
git -C "$upstream" commit -qm 'without update hooks'
expect_update 0 env
[[ ! -s $CALLS ]]

# A real workspace suggestion hook run after a Git update makes only a list query.
mkdir -p "$upstream/hooks/update" "$scratch/bin"
cp -a "$root/lib/." "$upstream/lib/"
cp "$root/hooks/update/90-rebuild-suggestion" "$upstream/hooks/update/"
git -C "$upstream" add hooks lib
git -C "$upstream" commit -qm 'suggest workspace rebuild'
cat >"$scratch/bin/docker" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$CALLS"
[[ $* == 'ps --all --filter label=dev.baibysitter.managed=true --filter label=dev.baibysitter.image --format {{.Names}}' ]]
printf '%s\n' work-one work-two
STUB
chmod +x "$scratch/bin/docker"
expect_update 0 env PATH="$scratch/bin:$PATH" B9R_ENGINE=docker B9R_RUNTIME=runc
grep -Fxq '  b9r rebuild work-one work-two' "$scratch/out"
diff -u <(printf '%s\n' 'ps --all --filter label=dev.baibysitter.managed=true --filter label=dev.baibysitter.image --format {{.Names}}') "$CALLS"

# The dispatcher validates and exports the config before starting hooks.
mkdir -p "$scratch/hook-checkout/hooks/update" "$scratch/hook-checkout/proxies/cliproxyapi"
cp "$root/hooks/update/10-llm-proxy" "$scratch/hook-checkout/hooks/update/"
cat >"$scratch/hook-checkout/proxies/cliproxyapi/proxy.sh" <<'STUB'
#!/usr/bin/env bash
[[ $# == 2 && $1 == update && /dev/fd/0 -ef /dev/null ]]
printf '%s %s\n' "$1" "$2" >>"$CALLS"
STUB
: >"$CALLS"
env B9R_ROOT="$scratch/hook-checkout" B9R_ENGINE=docker B9R_RUNTIME=runc "$scratch/hook-checkout/hooks/update/10-llm-proxy"
diff -u <(printf 'update docker\n') "$CALLS"

# Selecting a branch discards tracked edits but leaves unrelated untracked data.
printf '\n# discard this edit\n' >>"$checkout/b9r"
printf 'keep me\n' >"$checkout/operator-data"
printf 'operator-ignored\n' >>"$checkout/.git/info/exclude"
printf 'keep ignored\n' >"$checkout/operator-ignored"
: >"$CALLS"
expect_target 0 feat/git-proxy-create env
test "$(git -C "$checkout" branch --show-current)" = feat/git-proxy-create
git -C "$checkout" diff --quiet
grep -Fxq 'keep me' "$checkout/operator-data"
grep -Fxq 'keep ignored' "$checkout/operator-ignored"
: >"$CALLS"
expect_update 0 env
test "$(git -C "$checkout" branch --show-current)" = feat/git-proxy-create

# The fetched remote-tracking name also passes directly to Git (and detaches HEAD).
expect_target 0 origin/feat/git-proxy-create env
test "$(git -C "$checkout" rev-parse HEAD)" = "$(git -C "$checkout" rev-parse origin/feat/git-proxy-create)"
! git -C "$checkout" symbolic-ref --quiet HEAD
expect_update 1 env
grep -Fq 'switch to a branch before updating' "$scratch/err"

# Explicit branch selection switches back; the next no-argument update fast-forwards it.
expect_target 0 main env
test "$(git -C "$checkout" branch --show-current)" = main
expect_update 0 env
test "$(git -C "$checkout" rev-parse HEAD)" = "$(git -C "$upstream" rev-parse main)"

# Tags and commit IDs are passed directly to checkout and leave HEAD detached.
expect_target 0 v1.0.0 env
test "$(git -C "$checkout" rev-parse HEAD)" = "$(git -C "$checkout" rev-parse v1.0.0)"
! git -C "$checkout" symbolic-ref --quiet HEAD
expect_update 1 env
grep -Fq 'switch to a branch before updating' "$scratch/err"
commit=$(git -C "$upstream" rev-parse main)
expect_target 0 "$commit" env
test "$(git -C "$checkout" rev-parse HEAD)" = "$commit"
! git -C "$checkout" symbolic-ref --quiet HEAD

# More than one Git argument is rejected by b9r, not forwarded as arguments.
status=0
env "$checkout/b9r" update main v1.0.0 >"$scratch/out" 2>"$scratch/err" || status=$?
[[ $status == 2 ]]
grep -Fq 'Usage: b9r update [<git-argument>]' "$scratch/err"

printf 'The Git updater handles branch, tag, commit and no-argument updates.\n'
