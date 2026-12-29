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
source "$root/lib/defaults.sh"
export LEAF_IMAGE=$B9R_DEFAULT_DIAG_LEAF_IMAGE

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
                        if [[ ${DIAG_PROXY:-running} == legacy ]]; then
                            printf '%s running cliproxyapi - - none\n' "$OUTER_ID"
                        elif [[ ${DIAG_PROXY:-running} == unhealthy ]]; then
                            printf '%s running cliproxyapi b9r-proxy-llm cliproxyapi unhealthy\n' "$OUTER_ID"
                        else
                            printf '%s %s cliproxyapi b9r-proxy-llm cliproxyapi healthy\n' "$OUTER_ID" "${DIAG_PROXY:-running}"
                        fi ;;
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
        printf '%s\n' "$TEST_IMAGE" >"$3" ;;
    create) [[ ${*: -1} == "$TEST_IMAGE" ]]; printf '%s\n' "$OUTER_ID" ;;
    start) [[ ${DIAG_FAIL-} != workspace ]] ;;
    logs) printf 'workspace fixture logs\n' ;;
    rm)
        [[ $2 == --force && $3 == "$OUTER_ID" ]]
        if [[ ${DIAG_FAIL-} == outer-cleanup ]]; then exit 124; fi ;;
    image)
        case "$*" in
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
        case "$*" in
            '/bin/true') : ;;
            "$guest docker image load --quiet")
                grep -Fxq 'leaf image'
                [[ ${DIAG_FAIL-} != load ]] || exit 24
                printf 'Loaded image: %s\n' "$LEAF_IMAGE" ;;
            "$guest docker run --rm --pull=never --network=none --entrypoint /bin/true $LEAF_IMAGE")
                [[ ${DIAG_FAIL-} != dind ]] ;;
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
outer_remove="rm --force $OUTER_ID"

check_cleanup() {
    diff -u <(printf '%s\n' "$outer_remove") <(grep -F 'rm --force ' "$DIAG_CALLS")
}

"$cli" diag >"$scratch/result"
grep -Fxq 'Engine: docker' "$scratch/result"
grep -Fxq 'Runtime: sysbox' "$scratch/result"
grep -Fxq 'b9r-proxy-llm is running (port 8317 ready).' "$scratch/result"
grep -Fxq '✅ debian-13 workspace starts' "$scratch/result"
grep -Fxq '✅ Inner Docker daemon ready' "$scratch/result"
grep -Fxq '✅ Docker-in-Docker' "$scratch/result"
cmp "$images/debian-13/Dockerfile" "$DIAG_RECIPE"
check_cleanup
if grep -Eq '^create .*--privileged|^create .*docker\.sock|docker run .*--privileged|docker run .*--detach' "$DIAG_CALLS"; then exit 1; fi

# The only archive is the pinned BusyBox image, never the full workspace.
# The guest loads and runs the same tag offline; a cache hit needs no pull.
diff -u <(printf '%s\n' "image save $LEAF_IMAGE") \
    <(grep -F 'image save ' "$DIAG_CALLS")
test "$(grep -c '^build ' "$DIAG_CALLS")" -eq 1
grep -Fxq "image inspect $LEAF_IMAGE" "$DIAG_CALLS"
if grep -Eq '(^| )pull ' "$DIAG_CALLS"; then exit 1; fi
grep -Fxq "exec --interactive $OUTER_ID /usr/local/bin/b9r-dind docker image load --quiet" "$DIAG_CALLS"
grep -Fxq "exec $OUTER_ID /usr/local/bin/b9r-dind docker run --rm --pull=never --network=none --entrypoint /bin/true $LEAF_IMAGE" "$DIAG_CALLS"
test "$(grep -c 'docker run --' "$DIAG_CALLS")" -eq 1
if grep -Fxq "image save $TEST_IMAGE" "$DIAG_CALLS"; then exit 1; fi

: >"$DIAG_CALLS"
DIAG_LEAF_MISSING=yes "$cli" diag >"$scratch/result"
grep -Fxq '✅ Docker-in-Docker' "$scratch/result"
diff -u <(printf '%s\n' "image inspect $LEAF_IMAGE" "pull $LEAF_IMAGE" "image save $LEAF_IMAGE") \
    <(grep -Fx -e "image inspect $LEAF_IMAGE" -e "pull $LEAF_IMAGE" -e "image save $LEAF_IMAGE" "$DIAG_CALLS")
check_cleanup

for stage in workspace daemon load dind leaf-save leaf-pull; do
    : >"$DIAG_CALLS"
    status=0
    DIAG_FAIL=$stage DIAG_LEAF_MISSING=yes "$cli" diag >"$scratch/result" 2>"$scratch/errors" || status=$?
    test "$status" -eq 1
    check_cleanup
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
            if grep -Eq '^(image save|exec .*docker run)' "$DIAG_CALLS"; then exit 1; fi ;;
        load|leaf-save|leaf-pull)
            grep -Fxq '❌ Docker-in-Docker' "$scratch/result"
            if grep -Fq 'docker run --' "$DIAG_CALLS"; then exit 1; fi
            if [[ $stage == leaf-pull ]]; then
                grep -Fq "b9r diag: could not pull diagnostic image $LEAF_IMAGE using docker" "$scratch/errors"
                if grep -Fq 'image save ' "$DIAG_CALLS"; then exit 1; fi
            fi ;;
        dind)
            grep -Fxq '❌ Docker-in-Docker' "$scratch/result"
            grep -Fxq "exec $OUTER_ID /usr/local/bin/b9r-dind docker run --rm --pull=never --network=none --entrypoint /bin/true $LEAF_IMAGE" "$DIAG_CALLS" ;;
    esac
done

# An outer workspace removal timeout must still fail diagnostics.
: >"$DIAG_CALLS"
status=0
DIAG_FAIL=outer-cleanup "$cli" diag >"$scratch/result" 2>"$scratch/errors" || status=$?
test "$status" -eq 1
grep -Fxq '✅ Docker-in-Docker' "$scratch/result"
check_cleanup
grep -Fxq "b9r diag: could not remove diagnostic container $OUTER_ID (status 124)" "$scratch/errors"

: >"$DIAG_CALLS"
DIAG_FAIL=daemon B9R_RUNTIME=builtin "$cli" diag >"$scratch/result" 2>"$scratch/errors"
grep -Fxq 'Runtime: builtin' "$scratch/result"
grep -Fxq '✅ debian-13 workspace starts' "$scratch/result"
grep -Fxq '⏭️ Inner Docker daemon ready (Docker unavailable)' "$scratch/result"
grep -Fxq '⏭️ Docker-in-Docker (prerequisite check did not pass)' "$scratch/result"
if grep -Eq '^(image save|exec .*docker run)' "$DIAG_CALLS"; then exit 1; fi

B9R_RUNTIME=builtin "$cli" diag >"$scratch/result"
grep -Fxq '✅ Inner Docker daemon ready' "$scratch/result"
grep -Fxq '✅ Docker-in-Docker' "$scratch/result"

for proxy_state in missing exited; do
    : >"$DIAG_CALLS"
    status=0
    DIAG_FAIL=daemon DIAG_PROXY=$proxy_state B9R_RUNTIME=builtin "$cli" diag >"$scratch/result" 2>"$scratch/errors" || status=$?
    case $proxy_state in
        missing) test "$status" -eq 0; grep -Fq 'b9r-proxy-llm: unconfigured (optional)' "$scratch/result" ;;
        exited) test "$status" -eq 1; grep -Fq 'Compose service is exited' "$scratch/errors" ;;
    esac
    grep -Fxq '✅ debian-13 workspace starts' "$scratch/result"
    if grep -Eq '^(container (create|start|exec)|volume)' "$DIAG_CALLS"; then exit 1; fi
done
cmp "$images/debian-13/Dockerfile" "$DIAG_RECIPE"

# The same readiness check runs, but the build follows the catalog default.
mkdir "$images/diag-fixture"
printf 'FROM scratch\n' >"$images/diag-fixture/Dockerfile"
printf 'diag-fixture\n' >"$images/default"
B9R_RUNTIME=builtin "$cli" diag >"$scratch/result"
grep -Fxq '✅ diag-fixture workspace starts' "$scratch/result"
cmp "$images/diag-fixture/Dockerfile" "$DIAG_RECIPE"

printf 'not-in-catalog\n' >"$images/default"
: >"$DIAG_CALLS"
if "$cli" diag >"$scratch/result" 2>"$scratch/errors"; then exit 1; fi
grep -Fq 'default must name one canonical image ID' "$scratch/errors"
test ! -s "$DIAG_CALLS"
