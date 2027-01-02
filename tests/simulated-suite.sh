#!/usr/bin/env bash
set -euo pipefail
# This fixture does not provision real Git SSH credentials.
export B9R_GIT_SSH_DIR=none
cd -- "$(dirname -- "$0")/.."
export LC_ALL=C

# The setup plan owns an independent temporary checkout and host fixture.
# Run it alongside the remaining suite without another runner or APT install.
plan_log=$(mktemp)
trap 'rm -f -- "$plan_log"' EXIT
printf 'Running tests/setup-plan.sh in parallel\n'
bash tests/setup-plan.sh >"$plan_log" 2>&1 &
plan_pid=$!

(
    for test in \
        setup compose http-proxy-lifecycle http-proxy-update llm-proxy active-workspace bash-completion zsh-completion images forward maintenance diag workspace-dind image-refresh \
        install update workspace-rebuild workspace-lock forward-update \
        update-notice defaults provision-user; do
        printf 'Running tests/%s.sh\n' "$test"
        bash "tests/$test.sh"
    done
) &
suite_pid=$!

status=0
wait "$suite_pid" || status=$?
wait "$plan_pid" || status=$?
printf 'Setup-plan results:\n'
cat "$plan_log"
exit "$status"
