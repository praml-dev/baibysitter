#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
mkdir "$scratch/bin" "$scratch/checkout"
cp -a "$root/"{b9r,lib,modules,images,proxies} "$scratch/checkout/"
export PATH="$scratch/bin:$PATH"
export DIAG_CALLS="$scratch/calls" DIAG_RECIPE="$scratch/recipe"
export OUTER_ID=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
export TEST_IMAGE=sha256:$OUTER_ID
export DIAGNOSTIC_IMAGE=sha256:8888888888888888888888888888888888888888888888888888888888888888
# Simulate a manifest digest on the outside and a distinct config ID inside.
export LOADED_IMAGE=sha256:7777777777777777777777777777777777777777777777777777777777777777
source "$root/lib/defaults.sh"
export LEAF_IMAGE=$B9R_DEFAULT_DIAG_LEAF_IMAGE
export INNER_ID=abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789

cat >"$scratch/bin/docker" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$DIAG_CALLS"
case "$1" in
    container)
        case "$2" in
            inspect)
                case "$4" in
                    *'.State.Status'*)
                        [[ ${*: -1} == b9r-proxy-llm && ${DIAG_PROXY:-running} != missing ]] || exit 1
                        printf '%s %s cliproxyapi\n' "$OUTER_ID" "${DIAG_PROXY:-running}" ;;
                    *'.Ports'*|*'.PortBindings'*) [[ ${*: -1} == "$OUTER_ID" ]] ;;
                    '{{.Image}}') [[ ${*: -1} == "$OUTER_ID" ]]; printf '%s\n' "$TEST_IMAGE" ;;
                    *) exit 99 ;;
                esac ;;
            ls) : ;;
            exec) [[ $3 == "$OUTER_ID" && $* == *'/dev/tcp/127.0.0.1/8317'* ]] ;;
            *) exit 99 ;;
        esac ;;
    info) printf 'server\nsysbox-runc\nrunsc\n' ;;
    build)
        [[ $2 == --iidfile && $4 == --file && ${*: -1} == "${5%/*/*}" ]]
        cp -- "$5" "$DIAG_RECIPE"
        if [[ " $* " == *' --target dind-diagnostic '* ]]; then
            [[ ${DIAG_FAIL-} != diagnostic-build ]] || exit 25
            printf '%s\n' "$DIAGNOSTIC_IMAGE" >"$3"
        else
            printf '%s\n' "$TEST_IMAGE" >"$3"
        fi ;;
    create) [[ ${*: -1} == "$TEST_IMAGE" ]]; printf '%s\n' "$OUTER_ID" ;;
    start) [[ ${DIAG_FAIL-} != workspace ]] ;;
    logs) printf 'workspace fixture logs\n' ;;
    rm)
        [[ $2 == --force && $3 == "$OUTER_ID" ]]
        if [[ ${DIAG_FAIL-} == outer-cleanup ]]; then exit 124; fi ;;
    image)
        case "$*" in
            "image save $TEST_IMAGE"|"image save $DIAGNOSTIC_IMAGE") printf 'test image\n' ;;
            "image inspect $LEAF_IMAGE") [[ ${DIAG_LEAF_MISSING-} != yes ]] ;;
            "image save $LEAF_IMAGE")
                [[ ${DIAG_FAIL-} != leaf-save ]] && printf 'leaf image\n' ;;
            *) exit 99 ;;
        esac ;;
    pull) [[ "$*" == "pull $LEAF_IMAGE" && ${DIAG_LEAF_MISSING-} == yes && ${DIAG_FAIL-} != leaf-pull ]] ;;
    exec)
        guest=/usr/local/bin/b9r-dind
        if [[ $2 == --interactive ]]; then shift; fi
        if [[ $2 == --user && $3 == 0 ]]; then
            [[ $4 == "$OUTER_ID" && $5 == "$guest" && $6 == status ]]
            if [[ ${DIAG_FAIL-} == daemon ]]; then
                printf 'fixture dockerd startup failure\n' >&2
                printf 'unavailable\n'
            else
                printf 'ready\n'
            fi
            exit 0
        fi
        [[ $2 == "$OUTER_ID" ]]
        shift 2
        loaded_ref=${DIAG_LOADED_TAG:-$LOADED_IMAGE}
        case "$*" in
            '/bin/true') : ;;
            "$guest docker image load --quiet")
                grep -Fxq 'test image'
                case ${DIAG_FAIL-} in
                    load) exit 24 ;;
                    load-invalid) printf 'Loaded image ID: not-a-digest\n'; exit 0 ;;
                    load-multiple) printf 'Loaded image ID: %s\nLoaded image: duplicate:latest\n' "$LOADED_IMAGE"; exit 0 ;;
                esac
                if [[ -n ${DIAG_LOADED_TAG-} ]]; then
                    printf 'Loaded image: %s\n' "$DIAG_LOADED_TAG"
                else
                    printf 'Loaded image ID: %s\n' "$LOADED_IMAGE"
                fi ;;
            "$guest docker exec --interactive b9r-diag-inner $guest docker image load --quiet")
                grep -Fxq 'leaf image' ;;
            "$guest docker run --rm --pull=never --network=none --entrypoint /bin/true $loaded_ref")
                [[ ${DIAG_FAIL-} != dind ]] ;;
            "$guest docker run --detach --privileged --pull=never --network=none --name b9r-diag-inner $loaded_ref --storage-driver=vfs --iptables=false --ip6tables=false --bridge=none --ip-forward=false") printf '%s\n' "$INNER_ID" ;;
            "$guest docker rm --force $INNER_ID")
                if [[ ${DIAG_FAIL-} == inner-cleanup ]]; then
                    printf 'fixture inner removal failure\n' >&2
                    exit 23
                fi ;;
            "$guest docker exec b9r-diag-inner $guest status")
                [[ ${DIAG_FAIL-} != nested-start ]] || exit 1
                printf 'ready\n' ;;
            "$guest docker logs --tail 40 b9r-diag-inner") printf 'fixture nested daemon logs\n' ;;
            "$guest docker exec b9r-diag-inner $guest docker run --rm --pull=never --network=none --entrypoint /bin/true $LEAF_IMAGE")
                [[ ${DIAG_FAIL-} != dindind ]] ;;
            *) exit 99 ;;
        esac ;;
    *) exit 99 ;;
esac
STUB
chmod +x "$scratch/bin/docker"

cli="$scratch/checkout/b9r"
images="$scratch/checkout/images"
"$cli" diag help | grep -Fxq 'Usage: b9r diag'
test -z "$("$cli" diag --list)"
test -z "$("$cli" diag --complete 1 '')"
test ! -e "$DIAG_CALLS"
export B9R_ENGINE=docker B9R_RUNTIME=sysbox
unset B9R_CREATE_ARGS
inner_remove="exec $OUTER_ID /usr/local/bin/b9r-dind docker rm --force $INNER_ID"
outer_remove="rm --force $OUTER_ID"

check_cleanup_order() {
    diff -u <(printf '%s\n' "$inner_remove" "$outer_remove") \
        <(grep -Fx -e "$inner_remove" -e "$outer_remove" "$DIAG_CALLS")
}

"$cli" diag >"$scratch/result"
grep -Fxq 'Engine: docker' "$scratch/result"
grep -Fxq 'Runtime: sysbox' "$scratch/result"
grep -Fxq 'b9r-proxy-llm is running (port 8317 ready).' "$scratch/result"
grep -Fxq '✅ debian-13 workspace starts' "$scratch/result"
grep -Fxq '✅ Docker-in-Docker' "$scratch/result"
grep -Fxq '✅ Docker-in-Docker-in-Docker' "$scratch/result"
cmp "$images/debian-13/Dockerfile" "$DIAG_RECIPE"
check_cleanup_order
if grep -Eq '^create .*--privileged|^create .*docker\.sock' "$DIAG_CALLS"; then exit 1; fi

# Export the small runtime image and then the leaf, not the full workspace.
# The shared package-refresh epoch and the regular build options reach both
# builds, while the actual outer workspace uses the full recipe.
diff -u <(printf '%s\n' "image save $DIAGNOSTIC_IMAGE" "image save $LEAF_IMAGE") \
    <(grep -F 'image save ' "$DIAG_CALLS")
grep -Fxq "image inspect $LEAF_IMAGE" "$DIAG_CALLS"
grep -Eq '^build .*--target dind-diagnostic --build-arg B9R_DIAGNOSTIC_UPDATE_EPOCH=[0-9]{4}-[0-9]{2}-[0-9]{2} ' "$DIAG_CALLS"
test "$(grep -c '^build ' "$DIAG_CALLS")" -eq 2
test "$(grep -c '^build .*--build-arg B9R_UPDATE_EPOCH=' "$DIAG_CALLS")" -eq 1
test "$(grep -c '^build .*--build-arg B9R_DIAGNOSTIC_UPDATE_EPOCH=' "$DIAG_CALLS")" -eq 1
if grep -Fxq "image save $TEST_IMAGE" "$DIAG_CALLS"; then exit 1; fi
if grep -Eq '(^| )pull ' "$DIAG_CALLS"; then exit 1; fi
grep -Fxq "exec $OUTER_ID /usr/local/bin/b9r-dind docker run --rm --pull=never --network=none --entrypoint /bin/true $LOADED_IMAGE" "$DIAG_CALLS"
if grep -E "docker run .* ($TEST_IMAGE|$DIAGNOSTIC_IMAGE)( |$)" "$DIAG_CALLS"; then exit 1; fi
# Ordinary operator cache/pull flags are preserved on both builds.
: >"$DIAG_CALLS"
B9R_CREATE_ARGS='--pull --no-cache' "$cli" diag >"$scratch/result"
test "$(grep -c '^build .*--pull --no-cache ' "$DIAG_CALLS")" -eq 2
check_cleanup_order
# Output overrides and the imported named bootstrap context must not trigger
# a second build or overwrite an operator-selected image reference.
for options in '--tag operator/workspace:diag' '--build-context bootstrap=container-image://local/bootstrap --pull=never'; do
    : >"$DIAG_CALLS"
    B9R_CREATE_ARGS="$options" "$cli" diag >"$scratch/result"
    grep -Fxq '✅ Docker-in-Docker-in-Docker' "$scratch/result"
    test "$(grep -c '^build ' "$DIAG_CALLS")" -eq 1
    grep -Fxq "image save $TEST_IMAGE" "$DIAG_CALLS"
    check_cleanup_order
done
# Some archive formats preserve a name instead of returning a bare ID.
: >"$DIAG_CALLS"
DIAG_LOADED_TAG=localhost/b9r-diag-fixture:v1 "$cli" diag >"$scratch/result"
grep -Fxq '✅ Docker-in-Docker-in-Docker' "$scratch/result"
grep -Fq 'docker run --rm --pull=never --network=none --entrypoint /bin/true localhost/b9r-diag-fixture:v1' "$DIAG_CALLS"
check_cleanup_order
: >"$DIAG_CALLS"
DIAG_LEAF_MISSING=yes "$cli" diag >"$scratch/result"
grep -Fxq '✅ Docker-in-Docker-in-Docker' "$scratch/result"
grep -Fxq "pull $LEAF_IMAGE" "$DIAG_CALLS"
check_cleanup_order

for stage in workspace daemon diagnostic-build load load-invalid load-multiple dind nested-start dindind leaf-save leaf-pull; do
    : >"$DIAG_CALLS"
    status=0
    DIAG_FAIL=$stage DIAG_LEAF_MISSING=yes "$cli" diag >"$scratch/result" 2>"$scratch/errors" || status=$?
    test "$status" -eq 1
    grep -Fxq "rm --force $OUTER_ID" "$DIAG_CALLS"
    case "$stage" in
        workspace)
            grep -Fxq '❌ debian-13 workspace starts' "$scratch/result"
            grep -Fxq '⏭️ Inner Docker daemon ready (prerequisite check did not pass)' "$scratch/result"
            if grep -Fq 'b9r-dind' "$DIAG_CALLS"; then exit 1; fi ;;
        daemon)
            grep -Fxq '✅ debian-13 workspace starts' "$scratch/result"
            grep -Fxq '❌ Inner Docker daemon ready' "$scratch/result"
            grep -Fxq '⏭️ Docker-in-Docker (prerequisite check did not pass)' "$scratch/result"
            grep -Fq 'fixture dockerd startup failure' "$scratch/errors"
            if grep -Eq '^(image save|exec .*docker run)|^build .*--target dind-diagnostic' "$DIAG_CALLS"; then exit 1; fi ;;
        diagnostic-build|load|load-invalid|load-multiple)
            grep -Fxq '❌ Docker-in-Docker' "$scratch/result"
            grep -Fxq '⏭️ Docker-in-Docker-in-Docker (prerequisite check did not pass)' "$scratch/result"
            if grep -Fq 'docker run --' "$DIAG_CALLS"; then exit 1; fi
            if [[ $stage == diagnostic-build ]] && grep -Fq 'image save ' "$DIAG_CALLS"; then exit 1; fi ;;
        dind)
            grep -Fxq '❌ Docker-in-Docker' "$scratch/result"
            grep -Fxq '⏭️ Docker-in-Docker-in-Docker (prerequisite check did not pass)' "$scratch/result"
            if grep -Fq 'docker run --detach' "$DIAG_CALLS"; then exit 1; fi ;;
        nested-start|dindind|leaf-save|leaf-pull)
            grep -Fxq '❌ Docker-in-Docker-in-Docker' "$scratch/result"
            check_cleanup_order
            if [[ $stage == nested-start ]]; then
                grep -Fxq 'fixture nested daemon logs' "$scratch/errors"
            fi
            if [[ $stage == nested-start || $stage == leaf-save || $stage == leaf-pull ]]; then
                if grep -Fq "docker run --rm --pull=never --network=none --entrypoint /bin/true $LEAF_IMAGE" "$DIAG_CALLS"; then exit 1; fi
            fi
            if [[ $stage == leaf-pull ]]; then
                grep -Fq "b9r diag: could not pull diagnostic image $LEAF_IMAGE using docker" "$scratch/errors"
            fi ;;
    esac
done

# Even when an inner removal fails, still clean up the outer workspace;
# neither a nested removal failure nor an outer deadline is a success.
for stage in inner-cleanup outer-cleanup; do
    : >"$DIAG_CALLS"
    status=0
    DIAG_FAIL=$stage "$cli" diag >"$scratch/result" 2>"$scratch/errors" || status=$?
    test "$status" -eq 1
    grep -Fxq '✅ Docker-in-Docker-in-Docker' "$scratch/result"
    check_cleanup_order
    case "$stage" in
        inner-cleanup)
            grep -Fxq 'fixture inner removal failure' "$scratch/errors"
            grep -Fxq "b9r diag: could not remove nested diagnostic container $INNER_ID (status 23)" "$scratch/errors" ;;
        outer-cleanup)
            grep -Fxq "b9r diag: could not remove diagnostic container $OUTER_ID (status 124)" "$scratch/errors" ;;
    esac
done

: >"$DIAG_CALLS"
DIAG_FAIL=daemon B9R_RUNTIME=builtin "$cli" diag >"$scratch/result" 2>"$scratch/errors"
grep -Fxq 'Runtime: builtin' "$scratch/result"
grep -Fxq '✅ debian-13 workspace starts' "$scratch/result"
grep -Fxq '⏭️ Inner Docker daemon ready (Docker unavailable)' "$scratch/result"
grep -Fxq '⏭️ Docker-in-Docker (prerequisite check did not pass)' "$scratch/result"
if grep -Eq '^(image save|exec .*docker run)|^build .*--target dind-diagnostic' "$DIAG_CALLS"; then exit 1; fi

B9R_RUNTIME=builtin "$cli" diag >"$scratch/result"
grep -Fxq '✅ Inner Docker daemon ready' "$scratch/result"
grep -Fxq '✅ Docker-in-Docker' "$scratch/result"

for proxy_state in missing exited; do
    : >"$DIAG_CALLS"
    status=0
    DIAG_FAIL=daemon DIAG_PROXY=$proxy_state B9R_RUNTIME=builtin "$cli" diag >"$scratch/result" 2>"$scratch/errors" || status=$?
    case $proxy_state in
        missing) test "$status" -eq 0; grep -Fq 'b9r-proxy-llm: unconfigured (optional)' "$scratch/result" ;;
        exited) test "$status" -eq 1; grep -Fq 'container is exited' "$scratch/errors" ;;
    esac
    grep -Fxq '✅ debian-13 workspace starts' "$scratch/result"
    if grep -Eq '^(container (create|start|exec)|volume)' "$DIAG_CALLS"; then exit 1; fi
done
cmp "$images/debian-13/Dockerfile" "$DIAG_RECIPE"

# The same readiness check runs, but the build follows the catalog default.
mkdir "$images/diag-fixture"
printf 'FROM scratch\n' >"$images/diag-fixture/Dockerfile"
printf 'diag-fixture\n' >"$images/default"
: >"$DIAG_CALLS"
B9R_RUNTIME=builtin "$cli" diag >"$scratch/result"
test "$(grep -c '^build ' "$DIAG_CALLS")" -eq 1
grep -Fxq "image save $TEST_IMAGE" "$DIAG_CALLS"
grep -Fxq '✅ diag-fixture workspace starts' "$scratch/result"
cmp "$images/diag-fixture/Dockerfile" "$DIAG_RECIPE"

printf 'not-in-catalog\n' >"$images/default"
: >"$DIAG_CALLS"
if "$cli" diag >"$scratch/result" 2>"$scratch/errors"; then exit 1; fi
grep -Fq 'default must name one canonical image ID' "$scratch/errors"
test ! -s "$DIAG_CALLS"
