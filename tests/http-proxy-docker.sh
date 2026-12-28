#!/usr/bin/env bash
set -euo pipefail
export B9R_ENGINE=docker B9R_RUNTIME=builtin
name=b9r-http-proxy-ci-${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-1}
trap './b9r rm --name "$name" >/dev/null 2>&1 || true' EXIT
create_status=0
./b9r create debian-13 as "$name" >"${RUNNER_TEMP:-/tmp}/http-proxy-create.log" 2>&1 || create_status=$?
cat "${RUNNER_TEMP:-/tmp}/http-proxy-create.log"
if (( create_status != 0 )); then
    grep -Fq "workspace $name was created, but inference setup failed" "${RUNNER_TEMP:-/tmp}/http-proxy-create.log"
fi
docker inspect "$name" >/dev/null
run() { docker exec "$name" "$@"; }
# Explicitly bypass any inherited proxy settings and verify both proxy schemes.
run curl --disable --noproxy '' --proxy http://b9r-proxy-http:3128 --fail --silent --show-error --max-time 30 http://deb.debian.org/ >/dev/null
run curl --disable --noproxy '' --proxy http://b9r-proxy-http:3128 --fail --silent --show-error --max-time 30 https://downloads.claude.ai/claude-code/apt/stable/dists/stable/InRelease >/dev/null
# Login shells receive standard variables; noninteractive sudo APT uses the
# image's system-wide APT config and does not depend on sudo env preservation.
run bash -lc 'test "$HTTP_PROXY" = http://b9r-proxy-http:3128 && test "$https_proxy" = http://b9r-proxy-http:3128'
run sh -ec 'test -s /etc/apt/apt.conf.d/90-b9r-http-proxy; sudo apt-get update 2>&1 | tee /tmp/http-proxy-apt-update.log; ! grep -E "^(Err:|W: Failed to fetch|E: )" /tmp/http-proxy-apt-update.log; ls /var/lib/apt/lists/*Packages* >/dev/null; ls /var/lib/apt/lists/*claude*InRelease >/dev/null'
printf 'PASS: disposable workspace HTTP, HTTPS, Debian, and Claude APT indexes via proxy.\n'
