#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
trap 'printf "Update fixture failed on line %s\n" "$LINENO" >&2; tail -n 25 "$scratch/out" "$scratch/err" >&2' ERR
export LC_ALL=C HOME="$scratch/home" GIT_ALLOW_PROTOCOL=file GIT_CONFIG_NOSYSTEM=1
mkdir "$HOME"
upstream="$scratch/upstream"
checkout="$scratch/checkout"
export CALLS="$scratch/calls" LOCK="$checkout/.git/b9r-update.lock"
git init -q --initial-branch=main "$upstream"
git -C "$upstream" config user.name 'b9r CI'
git -C "$upstream" config user.email ci@example.invalid
mkdir "$upstream/modules" "$upstream/lib"
cp "$root/b9r" "$upstream/"
cp "$root/lib/defaults.sh" "$upstream/lib/"
source "$root/lib/defaults.sh"
git config --global "url.file://$upstream.insteadOf" "$B9R_DEFAULT_BAIBYSITTER_GIT_URL"

fixture_module() {
    local revision=$1 file=$2
    printf '#!/usr/bin/env bash\nset -euo pipefail\nrevision=%s\n' "$revision" >"$file"
    cat >>"$file" <<'STUB'
printf '%s %s\n' "${0##*/}" "$revision" >>"$CALLS"
[[ $# == 1 && $1 == update && /dev/fd/0 -ef /dev/null ]]
for fd in /proc/$$/fd/*; do
    if [[ $fd -ef $LOCK ]]; then exit 90; fi
done
[[ ${FAIL_PROXY_UPDATE-} != 1 ]]
STUB
    chmod +x "$file"
}
fixture_workspaces() {
    local revision=$1 file=$2
    printf '#!/usr/bin/env bash\nset -euo pipefail\nrevision=%s\n' "$revision" >"$file"
    cat >>"$file" <<'STUB'
printf '%s %s\n' "${0##*/}" "$revision" >>"$CALLS"
[[ $# == 0 ]]
for fd in /proc/$$/fd/*; do
    if [[ $fd -ef $LOCK ]]; then exit 90; fi
done
read -r input
[[ $input == 'workspace input' && ${FAIL_WORKSPACES_UPDATE-} != 1 ]]
STUB
}
fixture_module old "$upstream/modules/llm-proxy"
fixture_module unrelated "$upstream/modules/create"
fixture_workspaces old "$upstream/lib/update-workspaces.sh"
git -C "$upstream" add .
git -C "$upstream" commit -qm initial
git clone -q "$B9R_DEFAULT_BAIBYSITTER_GIT_URL" "$checkout"
fixture_module new "$upstream/modules/llm-proxy"
fixture_workspaces new "$upstream/lib/update-workspaces.sh"
git -C "$upstream" add modules lib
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

expect_update 1 env FAIL_PROXY_UPDATE=1
diff -u <(printf 'llm-proxy new\n') "$CALLS"
grep -Fq 'the checkout is already updated, but the LLM proxy update failed' "$scratch/err"
test "$(git -C "$checkout" rev-parse HEAD)" = "$(git -C "$upstream" rev-parse HEAD)"

: >"$CALLS"
expect_update 1 env FAIL_WORKSPACES_UPDATE=1
diff -u <(printf 'llm-proxy new\nupdate-workspaces.sh new\n') "$CALLS"
grep -Fq 'the checkout is already updated, but the workspace update failed' "$scratch/err"
test "$(git -C "$checkout" rev-parse HEAD)" = "$(git -C "$upstream" rev-parse HEAD)"

: >"$CALLS"
expect_update 0 env
diff -u <(printf 'llm-proxy new\nupdate-workspaces.sh new\n') "$CALLS"

# Do not run local files that are absent from the upstream tree.
git -C "$upstream" rm -q modules/llm-proxy lib/update-workspaces.sh
git -C "$upstream" commit -qm 'without component updates'
: >"$CALLS"
expect_update 0 env
fixture_module untracked "$checkout/modules/llm-proxy"
fixture_workspaces untracked "$checkout/lib/update-workspaces.sh"
expect_update 0 env
test ! -s "$CALLS"
echo 'The Git updater invokes only the tracked proxy and workspace updates, in order.'
