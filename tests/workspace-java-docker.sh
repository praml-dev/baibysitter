#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "${BASH_SOURCE[0]%/*}/.." && pwd)
cd "$root"
export B9R_ENGINE=docker B9R_RUNTIME=runc
name=b9r-java-ci-${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-1}
port=18085
scratch=$(mktemp -d)
app_pid=
cleanup() {
    local status=$?
    if (( status != 0 )); then
        for log in create.stdout create.stderr app.stdout app.stderr curl.stderr; do
            if [[ -s $scratch/$log ]]; then
                printf '\n--- %s ---\n' "$log" >&2
                tail -n 100 -- "$scratch/$log" >&2
            fi
        done
    fi
    ./b9r rm --name "$name" >/dev/null 2>&1 || :
    if [[ -n $app_pid ]]; then
        kill "$app_pid" 2>/dev/null || :
        wait "$app_pid" 2>/dev/null || :
    fi
    rm -rf -- "$scratch"
}
trap cleanup EXIT

create_status=0
./b9r create debian-13-java-25 as "$name" >"$scratch/create.stdout" 2>"$scratch/create.stderr" || create_status=$?
printf 'b9r create exit status: %s\n' "$create_status"
if (( create_status != 0 )); then
    # Inference is not required for Java; a failed image build is not acceptable.
    grep -Fq "workspace $name was created, but inference setup failed" "$scratch/create.stderr"
fi

run=(./b9r run --name "$name" --as "$(id -un)" --)
"${run[@]}" git --version
"${run[@]}" javac -version >"$scratch/javac"
grep -Eq '^javac 25([.+]|$)' "$scratch/javac"
"${run[@]}" mvn --version >"$scratch/maven"
grep -E 'Apache Maven 3\.9\.' "$scratch/maven"
grep -E 'Java version: 25([.,+]|$).*Eclipse Adoptium' "$scratch/maven"
tar -C examples/spring-boot -cf - . |
    "${run[@]}" bash -ec 'cd -- "/home/$(id -un)"; mkdir spring-demo; tar -xf - -C spring-demo'

./b9r forward "$port:$name:8080"
timeout 360s "${run[@]}" bash -ec '
    cd -- "/home/$(id -un)/spring-demo"
    test ! -e .smoke-repository
    exec mvn -B -ntp -Dmaven.repo.local="$PWD/.smoke-repository" \
        -Dspring-boot.run.arguments=--server.address=0.0.0.0 spring-boot:run
' >"$scratch/app.stdout" 2>"$scratch/app.stderr" &
app_pid=$!

deadline=$((SECONDS + 340))
while (( SECONDS < deadline )); do
    if body=$(curl --noproxy '*' -fsS --max-time 3 "http://127.0.0.1:$port/hello" 2>"$scratch/curl.stderr"); then
        test "$body" = 'Hello from Java 25'
        proxy_logs=$(docker logs b9r-proxy-http 2>&1)
        grep -Fq 'CONNECT repo.maven.apache.org:443' <<<"$proxy_logs"
        printf 'PASS: Spring Boot on Temurin 25 resolved Maven Central through Squid and answered through b9r forward.\n'
        exit 0
    fi
    if ! kill -0 "$app_pid" 2>/dev/null; then
        app_status=0
        wait "$app_pid" || app_status=$?
        app_pid=
        printf 'Spring Boot exited before answering (status %s).\n' "$app_status" >&2
        exit 1
    fi
    sleep 2
done
printf 'Spring Boot did not answer before the deadline.\n' >&2
exit 1
