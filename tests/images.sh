#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
scratch=$(mktemp -d)
# Isolate the fixture from the real Git SSH relay and its grants.
export B9R_GIT_SSH_DIR=none B9R_GIT_RELAY_STATE="$scratch/git-ssh"
trap 'rm -rf -- "$scratch"' EXIT
checkout="$scratch/checkout with spaces"
mkdir "$checkout" "$scratch/bin"
cp -a "$root/"{b9r,lib,modules,images,hooks} "$checkout/"
cli="$checkout/b9r"
images="$checkout/images"
printf '# local-only fixture\n' >"$checkout/config.sh"
mkdir "$checkout/.git"
export PATH="$scratch/bin:$PATH" B9R_ENGINE=docker B9R_RUNTIME=runc
export MOCK_CALLS="$scratch/calls" MOCK_ID=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa

cat >"$scratch/bin/docker" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$MOCK_CALLS"
case "$1" in
    build)
        [[ $2 == --iidfile && $4 == --file && ${*: -1} == "${5%/*/*}" ]]
        context=${*: -1}
        if grep -Fxq 'ARG B9R_UPDATE_EPOCH' "$5"; then
            [[ $# == 8 && $6 == --build-arg && $7 =~ ^B9R_UPDATE_EPOCH=[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]
        else
            [[ $# == 6 ]]
        fi
        [[ -f $context/default-rootfs/etc/skel/.pi/agent/auth.json && -f $context/default-rootfs/usr/local/bin/b9r-workspace-helper && -x $context/default-rootfs/usr/local/bin/b9r-image && -x $context/default-rootfs/etc/b9r/image.d/bootstrap/30-pi ]]
        [[ ! -e $context/default-image-config ]]
        grep -Fxq '      B9R_APT_PROXY: http://b9r-proxy-http:3128' "$context/workspace-compose.yaml"
        ! grep -Fq 'COPY default-image-config/' "$5"
        [[ -f $context/default-rootfs/etc/apt/keyrings/claude-code.asc ]]
        grep -Fxq 'deb [signed-by=/etc/apt/keyrings/claude-code.asc] https://downloads.claude.ai/claude-code/apt/stable stable main' \
            "$context/default-rootfs/etc/apt/sources.list.d/claude-code.list"
        test "$(sha256sum "$context/default-rootfs/etc/apt/keyrings/claude-code.asc" | awk '{print $1}')" = \
            bd70a5e4a268002704024ceba7f8446024114e94f3f0bdd11c23a9e592be81c6
        [[ ! -e $context/config.sh && ! -e $context/.git ]]
        cp -- "$5" "$MOCK_CALLS.recipe"
        printf '%s\n' "$MOCK_ID" >"$3" ;;
    compose)
        if [[ $* == 'compose version --short' ]]; then printf '2.40.3\n'
        elif [[ $* == *' up --detach --no-deps --no-build --force-recreate workspace' ]]; then :
        else exit 99; fi ;;
    inspect) [[ $5 == '{{.Id}}' ]]; printf '%s\n' "$MOCK_ID" ;;
    ps) if [[ $* == *dev.baibysitter.managed=true* ]]; then printf 'managed-workspace\n'; fi ;;
    network) printf '%s b9r-workspaces local bridge true false workspace true false isolated\n' "$MOCK_ID" ;;
    info) if [[ $* == *--format* ]]; then printf 'server\nrunc\n'; fi ;;
    start|rm) : ;;
    exec) if [[ $* == "exec --user 0 $MOCK_ID /usr/local/bin/b9r-workspace-helper status" ]]; then printf 'ready\n'; fi ;;
    *) exit 99 ;;
esac
STUB
chmod +x "$scratch/bin/docker"
mkdir -p "$checkout/proxies/cliproxyapi" "$checkout/proxies/squid"
cp -a "$root/proxies/git-ssh" "$checkout/proxies/"
printf 'exit 0\n' >"$checkout/proxies/squid/proxy.sh"
printf 'exit 0\n' >"$checkout/proxies/cliproxyapi/proxy.sh"
source "$checkout/lib/images.sh"
image_catalog "$checkout" lint >/dev/null

mkdir "$images/fixture-image" "$images/not-an-entry"
printf 'FROM scratch\n' >"$images/fixture-image/Dockerfile"
"$cli" create help | grep -Fq 'create --images'
test "$("$cli" create --images)" = $'debian-13\ndebian-13-minimal\nfixture-image\nubuntu-24.04'
test "$("$cli" create --complete 1 '')" = $'--images\ndebian-13\ndebian-13-minimal\nfixture-image\nubuntu-24.04'
for name in debian-13 debian-13-minimal fixture-image ubuntu-24.04; do test "$("$cli" create --complete 2 "$name" '')" = $'as\n--name'; done
test -z "$("$cli" create --complete 2 default-rootfs '')"
test -z "$("$cli" create --complete 2 unknown '')"
test -z "$("$cli" create --complete 2 debian:13 '')"
test -z "$("$cli" create --complete 3 fixture-image as '')"
test ! -e "$MOCK_CALLS"
test "$("$cli" create --list)" = managed-workspace

# A broken unrelated recipe must not prevent a valid explicit or default lookup.
mkdir "$images/Bad_ID"
printf 'FROM scratch\n' >"$images/Bad_ID/Dockerfile"
test "$("$cli" create --images)" = $'debian-13\ndebian-13-minimal\nfixture-image\nubuntu-24.04'
test "$(image_catalog "$checkout" default)" = debian-13
"$cli" create fixture-image as fixture-ws >/dev/null
cmp "$MOCK_CALLS.recipe" "$images/fixture-image/Dockerfile"
source "$checkout/lib/images.sh"
if image_catalog "$checkout" lint >"$scratch/out" 2>"$scratch/err"; then exit 1; fi
grep -Fq 'invalid workspace image entry: Bad_ID' "$scratch/err"
rm -rf "$images/Bad_ID"

for form in as --name; do
    "$cli" create debian-13 "$form" debian-ws >/dev/null
    cmp "$MOCK_CALLS.recipe" "$images/debian-13/Dockerfile"
done
"$cli" create fixture-image as fixture-ws >/dev/null
cmp "$MOCK_CALLS.recipe" "$images/fixture-image/Dockerfile"
grep -Fq -- "--file $images/fixture-image/Dockerfile $images" "$MOCK_CALLS"

# The create path supplies the workspace context, while a setup probe
# runs only pre-up and never issues keys or invokes the removal phases.
export HOOK_CALLS="$scratch/hook-calls"
for phase in pre-up post-up pre-down post-down; do
    mkdir -p "$checkout/hooks/workspace/$phase"
    cat >"$checkout/hooks/workspace/$phase/05-observe" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
[[ $# == 0 ]]
printf '%s %s %s %s\n' "$B9R_HOOK_PHASE" "$B9R_WORKSPACE_MODE" "$B9R_WORKSPACE_NAME" "${B9R_WORKSPACE_ID:-none}" >>"$HOOK_CALLS"
STUB
    chmod +x "$checkout/hooks/workspace/$phase/05-observe"
done
test "$("$cli" create debian-13 as normal-ws)" = normal-ws
diff -u <(printf '%s\n' 'workspace/pre-up create normal-ws none' "workspace/post-up create normal-ws $MOCK_ID") "$HOOK_CALLS"
: >"$HOOK_CALLS"
B9R_ROOT="$checkout" bash -c 'source "$B9R_ROOT/lib/workspace.sh"; b9r_load_config "$B9R_ROOT/config.sh" && workspace_create probe-ws debian-13 probe' >/dev/null
diff -u <(printf '%s\n' 'workspace/pre-up probe probe-ws none') "$HOOK_CALLS"

: >"$MOCK_CALLS"
reject() {
    local expected=$1 status=0
    shift
    "$cli" "$@" >"$scratch/out" 2>"$scratch/err" || status=$?
    test "$status" -eq "$expected"
    test ! -s "$scratch/out"
    test ! -s "$MOCK_CALLS"
}
for name in unknown default-rootfs debian:13 debian-13-builtin docker.io/debian:13 ../debian-13 /tmp/Dockerfile ''; do
    reject 2 create "$name" as rejected
    grep -Fq 'unknown workspace image' "$scratch/err"
done
printf 'FROM scratch\n' >"$scratch/external"
mv "$images/fixture-image/Dockerfile" "$scratch/recipe"
ln -s "$scratch/external" "$images/fixture-image/Dockerfile"
reject 1 create fixture-image as rejected
grep -Fq 'invalid workspace image entry: fixture-image' "$scratch/err"
mv -Tf "$scratch/recipe" "$images/fixture-image/Dockerfile"
mkdir "$scratch/outside"
cp "$scratch/external" "$scratch/outside/Dockerfile"
ln -s "$scratch/outside" "$images/linked"
if image_catalog "$checkout" lint >"$scratch/out" 2>"$scratch/err"; then exit 1; fi
rm "$images/linked"
: >"$images/fixture-image/Dockerfile"
if image_catalog "$checkout" lint >"$scratch/out" 2>"$scratch/err"; then exit 1; fi
printf 'FROM scratch\n' >"$images/fixture-image/Dockerfile"
mv "$images/fixture-image" "$images/Bad_ID"
if image_catalog "$checkout" lint >"$scratch/out" 2>"$scratch/err"; then exit 1; fi
mv "$images" "$scratch/images"
mkdir "$images"
if image_catalog "$checkout" lint >"$scratch/out" 2>"$scratch/err"; then exit 1; fi
grep -Fq 'invalid workspace image default' "$scratch/err"
printf 'Workspace image catalog checks passed.\n'
