#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cli=$root/b9r
sandbox=$(mktemp -d)
trap 'rm -rf -- "$sandbox"' EXIT
export MOCK_DIR=$sandbox
export MOCK_ID=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
export MOCK_IMAGE=sha256:$MOCK_ID
export B9R_ENGINE=docker B9R_RUNTIME=gvisor
unset DOCKER_CONTEXT DOCKER_HOST
stage=$sandbox/'private stage'
mkdir -m 700 -- "$stage"
mkdir -m 755 -- "$stage/input" "$stage/skills"
mkdir -- "$sandbox/bin"
cat >"$sandbox/bin/docker" <<'DOCKER'
#!/usr/bin/env bash
set -euo pipefail
MOCK_DIR=$(cd -- "$(dirname -- "$0")/.." && pwd)
MOCK_ID=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
MOCK_IMAGE=sha256:$MOCK_ID
for key in MOCK_MODE MOCK_IMAGE_KIND MOCK_PROFILE MOCK_RUNTIME; do
    if [[ -f $MOCK_DIR/$key ]]; then printf -v "$key" '%s' "$(<"$MOCK_DIR/$key")"; fi
done
worker=false
if [[ $1 == --config ]]; then
    [[ -d $2 && ! -e $2/config.json && $3 == --host && $4 == unix:///var/run/docker.sock ]]
    [[ ! -v DOCKER_HOST && ! -v DOCKER_CONTEXT && ! -v TEST_NOT_INHERITED ]]
    worker=true
    printf '%s\n' "$5" >>"$MOCK_DIR/pinned-log"
    shift 4
fi
printf '%s\n' "$1" >>"$MOCK_DIR/log"
case "$1" in
    info)
        if [[ $worker == true ]]; then
            if [[ ${MOCK_MODE-} == unsupported-host ]]; then printf 'true/false/true/true\n'; else printf 'true/true/true/true\n'; fi
        fi ;;
    image)
        [[ $2 == inspect && ${@: -1} == "$MOCK_IMAGE" ]]
        [[ ${MOCK_MODE-} != missing-image ]] || exit 1
        printf '%s %s\n' "$MOCK_IMAGE" "${MOCK_IMAGE_KIND-plain}" ;;
    build) printf '%s\n' "$MOCK_IMAGE" ;;
    create)
        printf '%s\n' "$@" >"$MOCK_DIR/create-args"
        printf '%s\n' "$@" | grep '^dev.baibysitter.attempt=' >"$MOCK_DIR/attempt" || [[ $worker == false ]]
        touch "$MOCK_DIR/container"
        [[ ${MOCK_MODE-} != lost-create ]] || exit 124
        if [[ ${MOCK_MODE-} == interrupted-create ]]; then sleep 1; fi
        printf '%s\n' "$MOCK_ID" ;;
    start) [[ ${MOCK_MODE-} != failed-start ]] ;;
    exec)
        printf '%s\n' "$@" >"$MOCK_DIR/exec-args"
        [[ ${MOCK_MODE-} != failed-ready ]] ;;
    inspect)
        case "$5" in
            *NanoCpus*)
                if [[ ${MOCK_MODE-} == mismatched-profile ]]; then exit 1; fi
                printf 'runsc/none/true/false/64/268435456/268435456/1000000000/rw,nosuid,nodev,size=16m,mode=1777\n' ;;
            *Destination*)
                printf '/input bind %s/input false\n/skills bind %s/skills false\n' "$MOCK_DIR/private stage" "$MOCK_DIR/private stage" ;;
            *) printf '%s %s true %s\n' "$MOCK_ID" "${MOCK_RUNTIME-runsc}" "${MOCK_PROFILE-offline-worker}" ;;
        esac ;;
    rm)
        [[ ${@: -1} == "$MOCK_ID" ]]
        if [[ ${MOCK_MODE-} != unconfirmed ]]; then rm -f -- "$MOCK_DIR/container"; fi ;;
    container)
        [[ $2 == ls ]]
        if [[ ${MOCK_MODE-} == failed-query ]]; then exit 1; fi
        if [[ -f $MOCK_DIR/container ]]; then
            if [[ ${@: -1} == "id=$MOCK_ID" || ${@: -1} == "label=$(<"$MOCK_DIR/attempt")" ]]; then printf '%s\n' "$MOCK_ID"; fi
        fi ;;
    *) exit 2 ;;
esac
DOCKER
chmod +x "$sandbox/bin/docker"
export PATH="$sandbox/bin:$PATH"

fail() { printf '%s\n' "$*" >&2; exit 1; }
must_fail() { if "$@" >"$sandbox/out" 2>"$sandbox/error"; then fail "expected failure: $*"; fi; }
with_mock() {
    local key=$1 value=$2 rc=0
    shift 2
    printf '%s\n' "$value" >"$sandbox/$key"
    "$@" || rc=$?
    rm -- "$sandbox/$key"
    return "$rc"
}
create=("$cli" create worker --name fixture --image "$MOCK_IMAGE" --stage "$stage")
if [[ $EUID == 0 ]]; then
    must_fail "${create[@]}"
    grep -Fq 'non-root host caller' "$sandbox/error"
    printf 'Root refusal checked; rerun as an ordinary user for fixture cases.\n'
    exit 0
fi

must_fail "${create[@]}" --name second
must_fail "${create[@]}" --network host
must_fail "$cli" create worker --name fixture --image debian:latest --stage "$stage"
must_fail "$cli" create worker --name fixture --image "$MOCK_IMAGE" --stage "${stage#/}"
must_fail env B9R_ENGINE=podman B9R_RUNTIME=builtin "${create[@]}"
must_fail env B9R_RUNTIME=sysbox "${create[@]}"
ln -s -- "$stage" "$sandbox/symlink"
must_fail "$cli" create worker --name fixture --image "$MOCK_IMAGE" --stage "$sandbox/symlink"
chmod 755 "$stage"
must_fail "${create[@]}"
chmod 700 "$stage"
ln -s /etc/passwd "$stage/input/link"
must_fail "${create[@]}"
rm -- "$stage/input/link"
touch "$stage/input/.git"
must_fail "${create[@]}"
rm -- "$stage/input/.git"
touch "$stage/skills/test"
ln "$stage/skills/test" "$stage/input/hardlink"
must_fail "${create[@]}"
rm -- "$stage/input/hardlink"
mkfifo "$stage/input/socket-like"
must_fail "${create[@]}"
rm -- "$stage/input/socket-like"
mkdir -m 777 "$sandbox/unsafe"
mkdir -m 700 "$sandbox/unsafe/stage"
mkdir "$sandbox/unsafe/stage/input" "$sandbox/unsafe/stage/skills"
must_fail "$cli" create worker --name fixture --image "$MOCK_IMAGE" --stage "$sandbox/unsafe/stage"
grep -Fq 'replaceable directory' "$sandbox/error"
test ! -e "$sandbox/log"

must_fail with_mock MOCK_MODE unsupported-host "${create[@]}"
must_fail with_mock MOCK_MODE missing-image "${create[@]}"
must_fail with_mock MOCK_IMAGE_KIND volumes "${create[@]}"
test ! -e "$sandbox/create-args"

# Worker calls ignore the caller's context, environment and Docker CLI config.
[[ $(DOCKER_HOST=tcp://example.invalid:2376 DOCKER_CONTEXT=remote TEST_NOT_INHERITED=1 "${create[@]}") == fixture ]]
arg() { grep -Fxq -- "$1" "$sandbox/create-args"; }
for flag in --pull never runsc none --read-only ALL no-new-privileges --no-healthcheck /bin/sleep \
    "$(id -u):$(id -g)" 64 256m 1 HOME=/work /work:rw,nosuid,nodev,size=16m,mode=1777 \
    dev.baibysitter.profile=offline-worker dev.baibysitter.managed=true \
    "type=bind,src=$stage/input,dst=/input,readonly,bind-recursive=disabled" \
    "type=bind,src=$stage/skills,dst=/skills,readonly,bind-recursive=disabled"; do
    arg "$flag" || fail "missing create arg: $flag"
done
! arg --privileged || fail 'unexpected privileged mode'
[[ $(grep -c -- '^--mount$' "$sandbox/create-args") == 2 ]]
grep -Eq '^dev.baibysitter.attempt=[0-9a-f-]{36}$' "$sandbox/create-args"

DOCKER_CONTEXT=remote TEST_NOT_INHERITED=1 "$cli" run --worker --name fixture -- printf '%s' 'literal; arg'
grep -Fxq 'literal; arg' "$sandbox/exec-args"
execs=$(grep -cx exec "$sandbox/log")
must_fail "$cli" run --worker --name fixture --as root -- id
must_fail "$cli" run --worker --name fixture --tty -- id
must_fail "$cli" run --name fixture -- id
must_fail "$cli" shell --name fixture
[[ $(grep -cx exec "$sandbox/log") == "$execs" ]]
must_fail "$cli" rm --name fixture
must_fail with_mock MOCK_MODE unconfirmed "$cli" rm --worker --name fixture
grep -Fq 'could not be confirmed' "$sandbox/error"
must_fail with_mock MOCK_MODE failed-query "$cli" rm --worker --name fixture
[[ $(DOCKER_CONTEXT=remote "$cli" rm --worker --name fixture) == fixture ]]
test ! -e "$sandbox/container"

for mode in mismatched-profile failed-start failed-ready lost-create; do
    must_fail with_mock MOCK_MODE "$mode" "${create[@]}"
    test ! -e "$sandbox/container"
    if [[ $mode == lost-create ]]; then grep -Fq 'check Docker label dev.baibysitter.attempt=' "$sandbox/error"; fi
done

printf 'interrupted-create\n' >"$sandbox/MOCK_MODE"
"${create[@]}" >"$sandbox/out" 2>"$sandbox/error" &
cli_pid=$!
for ((i=0; i<50; i++)); do
    if [[ -f $sandbox/container ]]; then break; fi
    sleep 0.02
done
[[ $i != 50 ]]
kill -TERM "$cli_pid"
rc=0; wait "$cli_pid" || rc=$?
[[ $rc == 143 && ! -e $sandbox/container ]]
grep -Fq 'dev.baibysitter.attempt=' "$sandbox/error"
rm -- "$sandbox/MOCK_MODE"

# Developer workspaces still pass operator-selected users through and use the
# old create path (the image is built and worker-only flags are absent).
[[ $(B9R_RUNTIME=builtin "$cli" create debian-13 as normal) == normal ]]
grep -Fxq dev.baibysitter.runtime=builtin "$sandbox/create-args"
! arg --read-only || fail 'worker policy applied to developer workspace'
MOCK_PROFILE=developer MOCK_RUNTIME=builtin "$cli" run --name normal --as root -- id
grep -Fxq -- '--user' "$sandbox/exec-args"
grep -Fxq -- root "$sandbox/exec-args"
[[ $(MOCK_PROFILE=developer MOCK_RUNTIME=builtin "$cli" rm --name normal) == normal ]]
printf 'Offline worker profile, rejection, cleanup and developer regression cases passed.\n'
