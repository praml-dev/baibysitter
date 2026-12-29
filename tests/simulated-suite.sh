#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "$0")/.."
export LC_ALL=C

for test in \
    setup compose http-proxy-lifecycle http-proxy-update llm-proxy active-workspace bash-completion zsh-completion images forward maintenance diag workspace-dind image-refresh \
    install setup-plan update workspace-rebuild workspace-lock forward-update \
    update-notice defaults provision-user; do
    printf 'Running tests/%s.sh\n' "$test"
    bash "tests/$test.sh"
done
