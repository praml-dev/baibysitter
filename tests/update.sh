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
[[ $# == 1 && $1 == --update && /dev/fd/0 -ef /dev/null ]]
for fd in /proc/$$/fd/*; do
    if [[ $fd -ef $LOCK ]]; then exit 90; fi
done
printf '%s %s\n' "${0##*/}" "$revision" >>"$CALLS"
[[ ${FAIL_MODULE-} != "${0##*/}" ]]
STUB
    chmod +x "$file"
}
fixture_module old "$upstream/modules/alpha"
git -C "$upstream" add .
git -C "$upstream" commit -qm initial
git clone -q "$B9R_DEFAULT_BAIBYSITTER_GIT_URL" "$checkout"
fixture_module new "$upstream/modules/alpha"
fixture_module new "$upstream/modules/beta"
fixture_module local "$checkout/modules/untracked"
git -C "$upstream" add modules
git -C "$upstream" commit -qm updated

expect_update() {
    local expected=$1 status=0
    shift
    "$@" "$checkout/b9r" update >"$scratch/out" 2>"$scratch/err" < <(echo 'do not pass me') || status=$?
    [[ $status == "$expected" ]]
}
printf '\n# local edit\n' >>"$checkout/b9r"
expect_update 1 env
grep -Fq 'commit or stash your changes' "$scratch/err"
test ! -e "$CALLS"
git -C "$checkout" restore b9r

expect_update 1 env FAIL_MODULE=alpha
diff -u <(printf 'alpha new\nbeta new\n') "$CALLS"
grep -Fq 'alpha --update failed. The checkout is already updated' "$scratch/err"
test "$(git -C "$checkout" rev-parse HEAD)" = "$(git -C "$upstream" rev-parse HEAD)"

: >"$CALLS"
expect_update 0 env
diff -u <(printf 'alpha new\nbeta new\n') "$CALLS"
echo 'The Git updater calls tracked hooks from the new revision, even on retry.'
