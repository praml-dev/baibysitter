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
        [[ $2 == --iidfile && $4 == --file && $6 == "${5%/*}" ]]
        cp -- "$5" "$MOCK_CALLS.recipe"
        printf '%s\n' "$MOCK_ID" >"$3" ;;
    create) printf '%s\n' "$MOCK_ID" ;;
    ps) printf 'managed-workspace\n' ;;
    info|start|exec) : ;;
    *) exit 99 ;;
esac
STUB
chmod +x "$scratch/bin/podman"
ln -s podman "$scratch/bin/docker"

mkdir "$images/fixture-image" "$images/not-an-entry"
printf 'FROM scratch\n' >"$images/fixture-image/Dockerfile"
printf 'fixture:1\n' >"$images/fixture-image/aliases"

"$cli" create help | grep -Fq 'create --images'
test "$("$cli" create --images)" = $'debian-13\nfixture-image'
test "$("$cli" create --complete 1 '')" = $'--images\ndebian-13\nfixture-image\ndebian:13\nfixture:1'
for name in debian-13 debian:13 fixture-image fixture:1; do
    test "$("$cli" create --complete 2 "$name" '')" = $'as\n--name'
done
test -z "$("$cli" create --complete 2 unknown '')"
test -z "$("$cli" create --complete 3 fixture-image as '')"
test ! -e "$MOCK_CALLS"
test "$("$cli" create --list)" = managed-workspace

for name in debian-13 debian:13; do
    for form in as --name; do
        test "$("$cli" create "$name" "$form" debian-ws)" = debian-ws
        cmp "$MOCK_CALLS.recipe" "$images/debian-13/Dockerfile.builtin"
    done
done
test "$("$cli" create fixture:1 as fixture-ws)" = fixture-ws
cmp "$MOCK_CALLS.recipe" "$images/fixture-image/Dockerfile"
grep -Fq -- "--file $images/fixture-image/Dockerfile $images/fixture-image" "$MOCK_CALLS"

: >"$MOCK_CALLS"
reject() {
    local expected=$1 status=0
    shift
    "$cli" "$@" >"$scratch/out" 2>"$scratch/err" || status=$?
    test "$status" -eq "$expected"
    test ! -s "$scratch/out"
    test ! -s "$MOCK_CALLS"
}

for name in unknown debian-13-builtin docker.io/debian:13 ../debian-13 /tmp/Dockerfile ''; do
    reject 2 create "$name" as rejected
    grep -Fq 'unknown workspace image' "$scratch/err"
done

for duplicate in fixture:1 debian:13 debian-13; do
    printf 'fixture:1\n%s\n' "$duplicate" >"$images/fixture-image/aliases"
    reject 1 create --images
    reject 1 create debian-13 as rejected
    grep -Fq 'duplicate workspace image name' "$scratch/err"
    test "$("$cli" create --complete 1 '')" = --images
done
printf '$(touch marker)\n' >"$images/fixture-image/aliases"
reject 1 create --images
grep -Fq 'invalid workspace image alias' "$scratch/err"
rm "$images/fixture-image/aliases"

printf 'FROM scratch\n' >"$scratch/external"
mv "$images/fixture-image/Dockerfile" "$scratch/recipe"
ln -s "$scratch/external" "$images/fixture-image/Dockerfile"
reject 1 create fixture-image as rejected
grep -Fq 'invalid workspace image entry' "$scratch/err"
mv -Tf "$scratch/recipe" "$images/fixture-image/Dockerfile"
ln -s "$scratch/external" "$images/fixture-image/Dockerfile.builtin"
reject 1 create fixture-image as rejected
grep -Fq 'invalid builtin recipe' "$scratch/err"
rm "$images/fixture-image/Dockerfile.builtin"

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
