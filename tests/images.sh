#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
checkout="$scratch/checkout with spaces"
mkdir "$checkout" "$scratch/bin"
cp -a "$root/"{b9r,lib,modules,images} "$checkout/"
cli="$checkout/b9r"
images="$checkout/images"
export PATH="$scratch/bin:$PATH" B9R_ENGINE=podman B9R_RUNTIME=builtin
export MOCK_CALLS="$scratch/calls"
export MOCK_ID=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa

cat >"$scratch/bin/podman" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$MOCK_CALLS"
case "$1" in
    build)
        [[ $2 == --iidfile && $4 == --file ]]
        if [[ ${MOCK_NO_CACHE-} == 1 ]]; then
            [[ $# == 7 && $6 == --no-cache && $7 == "${5%/*/*}" ]]
        else
            [[ $# == 6 && $6 == "${5%/*/*}" ]]
        fi
        cp -- "$5" "$MOCK_CALLS.recipe"
        printf '%s\n' "$MOCK_ID" >"$3" ;;
    create) printf '%s\n' "$MOCK_ID" ;;
    ps) printf 'managed-workspace\n' ;;
    info|start) : ;;
    exec)
        if [[ $* == "exec --user 0 $MOCK_ID /usr/local/bin/b9r-dind status" ]]; then printf 'ready\n'; fi ;;
    *) exit 99 ;;
esac
STUB
chmod +x "$scratch/bin/podman"
ln -s podman "$scratch/bin/docker"

mkdir "$images/fixture-image" "$images/not-an-entry"
printf 'FROM scratch\n' >"$images/fixture-image/Dockerfile"

"$cli" create help | grep -Fq 'create --images'
test "$("$cli" create --images)" = $'debian-13\nfixture-image\nubuntu-24.04'
test "$("$cli" create --complete 1 '')" = $'--images\n--no-cache\ndebian-13\nfixture-image\nubuntu-24.04'
test "$("$cli" create --complete 2 --no-cache '')" = $'debian-13\nfixture-image\nubuntu-24.04'
test "$("$cli" create --complete 3 --no-cache '"debian-13"' '')" = $'as\n--name'
for name in debian-13 fixture-image ubuntu-24.04; do
    test "$("$cli" create --complete 2 "$name" '')" = $'as\n--name'
done
test -z "$("$cli" create --complete 2 unknown '')"
test -z "$("$cli" create --complete 2 debian:13 '')"
test -z "$("$cli" create --complete 3 fixture-image as '')"
test ! -e "$MOCK_CALLS"
test "$("$cli" create --list)" = managed-workspace

for form in as --name; do
    test "$("$cli" create debian-13 "$form" debian-ws)" = debian-ws
    cmp "$MOCK_CALLS.recipe" "$images/debian-13/Dockerfile"
done
test "$(MOCK_NO_CACHE=1 "$cli" create --no-cache debian-13 as clean-ws)" = clean-ws
grep -Fq -- "--file $images/debian-13/Dockerfile --no-cache $images" "$MOCK_CALLS"
test "$(MOCK_NO_CACHE=1 B9R_CREATE_ARGS=$'\t--no-cache\n' "$cli" create debian-13 --name env-ws)" = env-ws
test "$(MOCK_NO_CACHE=1 B9R_CREATE_ARGS=--no-cache "$cli" create --no-cache debian-13 as both-ws)" = both-ws
test "$("$cli" create fixture-image as fixture-ws)" = fixture-ws
cmp "$MOCK_CALLS.recipe" "$images/fixture-image/Dockerfile"
grep -Fq -- "--file $images/fixture-image/Dockerfile $images" "$MOCK_CALLS"

: >"$MOCK_CALLS"
reject() {
    local expected=$1 status=0
    shift
    "$cli" "$@" >"$scratch/out" 2>"$scratch/err" || status=$?
    test "$status" -eq "$expected"
    test ! -s "$scratch/out"
    test ! -s "$MOCK_CALLS"
}

reject 2 create --no-cache
reject 2 create --no-cache --images
reject 2 create --no-cache --no-cache debian-13 as rejected
B9R_CREATE_ARGS=$'--no-cache\n--pull' reject 2 create debian-13 as rejected
grep -Fq 'unsupported option in B9R_CREATE_ARGS: --pull' "$scratch/err"
B9R_CREATE_ARGS='$(exit 99)' reject 2 create debian-13 as rejected
test "$(B9R_CREATE_ARGS=--pull "$cli" create --images)" = $'debian-13\nfixture-image\nubuntu-24.04'
test ! -s "$MOCK_CALLS"

for name in unknown debian:13 debian-13-builtin docker.io/debian:13 ../debian-13 /tmp/Dockerfile ''; do
    reject 2 create "$name" as rejected
    grep -Fq 'unknown workspace image' "$scratch/err"
done

printf 'FROM scratch\n' >"$scratch/external"
mv "$images/fixture-image/Dockerfile" "$scratch/recipe"
ln -s "$scratch/external" "$images/fixture-image/Dockerfile"
reject 1 create fixture-image as rejected
grep -Fq 'invalid workspace image entry' "$scratch/err"
mv -Tf "$scratch/recipe" "$images/fixture-image/Dockerfile"
mkdir "$scratch/outside"
cp "$scratch/external" "$scratch/outside/Dockerfile"
ln -s "$scratch/outside" "$images/linked"
reject 1 create --images
rm "$images/linked"
: >"$images/fixture-image/Dockerfile"
reject 1 create --images
printf 'FROM scratch\n' >"$images/fixture-image/Dockerfile"
mv "$images/fixture-image" "$images/Bad_ID"
reject 1 create --images
mv "$images" "$scratch/images"
mkdir "$images"
reject 1 create --images
grep -Fq 'catalog is empty' "$scratch/err"
"$cli" create help | grep -Fq 'create --images'
test ! -s "$MOCK_CALLS"
printf 'Workspace image catalog checks passed.\n'
