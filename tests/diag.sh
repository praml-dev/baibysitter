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
                    *) exit 99 ;;
                esac ;;
            ls) : ;;
            exec) [[ $3 == "$OUTER_ID" && $* == *'/dev/tcp/127.0.0.1/8317'* ]] ;;
            *) exit 99 ;;
        esac ;;
    info) printf 'server\nsysbox-runc\nrunsc\n' ;;
    build) [[ $2 == --iidfile && $4 == - ]]; cat >"$DIAG_RECIPE"; printf '%s\n' "$TEST_IMAGE" >"$3" ;;
    create) printf '%s\n' "$OUTER_ID" ;;
    start) [[ ${DIAG_FAIL-} != workspace ]] ;;
    logs) printf 'workspace fixture logs\n' ;;
    rm) [[ $2 == --force && $3 == "$OUTER_ID" ]] ;;
    image) [[ $* == "image save $TEST_IMAGE" ]]; printf 'test image\n' ;;
    exec)
        if [[ $2 == --interactive ]]; then shift; fi
        [[ $2 == "$OUTER_ID" ]]
        shift 2
        case "$*" in
            "grep -qx VERSION_ID=\"13\" /etc/os-release"|'docker info') : ;;
            "docker image load --quiet"|'docker exec --interactive b9r-diag-inner docker image load --quiet')
                grep -Fxq 'test image' ;;
            "docker image save $TEST_IMAGE") printf 'test image\n' ;;
            "docker run --rm --pull=never --network=none --entrypoint /bin/true $TEST_IMAGE")
                [[ ${DIAG_FAIL-} != dind ]] ;;
            'docker run --detach --privileged --pull=never --network=none --name b9r-diag-inner '*) : ;;
            'timeout 60s sh -c '*) : ;;
            "docker exec b9r-diag-inner docker run --rm --pull=never --network=none --entrypoint /bin/true $TEST_IMAGE")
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
test ! -e "$DIAG_CALLS"
export B9R_ENGINE=docker B9R_RUNTIME=sysbox

"$cli" diag >"$scratch/result"
grep -Fxq 'Engine: docker' "$scratch/result"
grep -Fxq 'Runtime: sysbox' "$scratch/result"
grep -Fxq 'b9r-proxy-llm is running (port 8317 ready).' "$scratch/result"
grep -Fxq '✅ debian-13 workspace starts' "$scratch/result"
grep -Fxq '✅ Docker-in-Docker' "$scratch/result"
grep -Fxq '✅ Docker-in-Docker-in-Docker' "$scratch/result"
cmp "$images/debian-13/Dockerfile" "$DIAG_RECIPE"
grep -Fxq "rm --force $OUTER_ID" "$DIAG_CALLS"
if grep -Eq '^create .*--privileged|^create .*docker\.sock' "$DIAG_CALLS"; then exit 1; fi

for stage in workspace dind dindind; do
    : >"$DIAG_CALLS"
    status=0
    DIAG_FAIL=$stage "$cli" diag >"$scratch/result" 2>"$scratch/errors" || status=$?
    test "$status" -eq 1
    grep -Fxq "rm --force $OUTER_ID" "$DIAG_CALLS"
    case "$stage" in
        workspace)
            grep -Fxq '❌ debian-13 workspace starts' "$scratch/result"
            grep -Fxq '⏭️ Docker-in-Docker (prerequisite check did not pass)' "$scratch/result"
            if grep -Fq 'docker run' "$DIAG_CALLS"; then exit 1; fi ;;
        dind)
            grep -Fxq '❌ Docker-in-Docker' "$scratch/result"
            grep -Fxq '⏭️ Docker-in-Docker-in-Docker (prerequisite check did not pass)' "$scratch/result"
            if grep -Fq 'docker run --detach' "$DIAG_CALLS"; then exit 1; fi ;;
        dindind) grep -Fxq '❌ Docker-in-Docker-in-Docker' "$scratch/result" ;;
    esac
done

: >"$DIAG_CALLS"
B9R_RUNTIME=builtin "$cli" diag >"$scratch/result"
grep -Fxq 'Runtime: builtin' "$scratch/result"
grep -Fxq '✅ debian-13 workspace starts' "$scratch/result"
grep -Fxq '⏭️ Docker-in-Docker (builtin runtime has no inner Docker daemon)' "$scratch/result"
grep -Fxq '⏭️ Docker-in-Docker-in-Docker (builtin runtime has no inner Docker daemon)' "$scratch/result"
if grep -Fq 'docker run' "$DIAG_CALLS"; then exit 1; fi

for proxy_state in missing exited; do
    : >"$DIAG_CALLS"
    status=0
    DIAG_PROXY=$proxy_state B9R_RUNTIME=builtin "$cli" diag >"$scratch/result" 2>"$scratch/errors" || status=$?
    case $proxy_state in
        missing) test "$status" -eq 0; grep -Fq 'b9r-proxy-llm: unconfigured (optional)' "$scratch/result" ;;
        exited) test "$status" -eq 1; grep -Fq 'container is exited' "$scratch/errors" ;;
    esac
    grep -Fxq '✅ debian-13 workspace starts' "$scratch/result"
    if grep -Eq '^(container (create|start|exec)|volume)' "$DIAG_CALLS"; then exit 1; fi
done
cmp "$images/debian-13/Dockerfile.builtin" "$DIAG_RECIPE"

# The same readiness check runs, but the build follows the catalog default.
mkdir "$images/diag-fixture"
printf 'FROM scratch\n' >"$images/diag-fixture/Dockerfile"
printf 'diag-fixture\n' >"$images/default"
B9R_RUNTIME=builtin "$cli" diag >"$scratch/result"
grep -Fxq '✅ diag-fixture workspace starts' "$scratch/result"
cmp "$images/diag-fixture/Dockerfile" "$DIAG_RECIPE"

printf 'debian:13\n' >"$images/default"
: >"$DIAG_CALLS"
if "$cli" diag >"$scratch/result" 2>"$scratch/errors"; then exit 1; fi
grep -Fq 'default must name one canonical image ID' "$scratch/errors"
test ! -s "$DIAG_CALLS"
