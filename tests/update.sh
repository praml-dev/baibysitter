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
source "$root/lib/defaults.sh"
git config --global "url.file://$upstream.insteadOf" "$B9R_DEFAULT_BAIBYSITTER_GIT_URL"

fixture_hook() {
    local revision=$1 name=$2 file=$3
    printf '#!/usr/bin/env bash\nset -euo pipefail\nrevision=%s\nname=%s\n' "$revision" "$name" >"$file"
    cat >>"$file" <<'STUB'
printf '%s %s\n' "$name" "$revision" >>"$CALLS"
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
printf '\n# local edit\n' >>"$checkout/b9r"
expect_update 1 env
grep -Fq 'commit or stash your changes' "$scratch/err"
test ! -e "$CALLS"
git -C "$checkout" restore b9r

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

# Only direct, executable hooks tracked by the new HEAD can be invoked.
git -C "$upstream" rm -q hooks/update/10-llm-proxy hooks/update/20-workspaces
git -C "$upstream" commit -qm 'without update hooks'
: >"$CALLS"
expect_update 0 env
mkdir -p "$checkout/hooks/update"
fixture_hook untracked local "$checkout/hooks/update/00-untracked"
fixture_hook untracked local "$checkout/hooks/update/nested-hook"
mkdir -p "$checkout/hooks/update/directory"
fixture_hook untracked local "$checkout/hooks/update/directory/01-nested"
expect_update 0 env
if [[ -s $CALLS ]]; then exit 1; fi

# The real LLM hook loads config and calls the proxy adapter without the CLI module.
mkdir -p "$scratch/hook-checkout/hooks/update" "$scratch/hook-checkout/lib" "$scratch/hook-checkout/proxies/cliproxyapi"
cp "$root/hooks/update/10-llm-proxy" "$scratch/hook-checkout/hooks/update/"
cp "$root/lib/config.sh" "$scratch/hook-checkout/lib/"
printf '%s\n' 'export B9R_ENGINE=podman' >"$scratch/hook-checkout/config.sh"
cat >"$scratch/hook-checkout/proxies/cliproxyapi/proxy.sh" <<'STUB'
#!/usr/bin/env bash
[[ $# == 2 && $1 == update && /dev/fd/0 -ef /dev/null ]]
printf '%s %s\n' "$1" "$2" >>"$CALLS"
STUB
: >"$CALLS"
env -u B9R_ENGINE -u B9R_RUNTIME "$scratch/hook-checkout/hooks/update/10-llm-proxy"
env B9R_ENGINE=docker "$scratch/hook-checkout/hooks/update/10-llm-proxy"
diff -u <(printf 'update podman\nupdate docker\n') "$CALLS"

echo 'The Git updater invokes only direct, tracked update hooks in order.'
