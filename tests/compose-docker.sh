#!/usr/bin/env bash
# Run only on a disposable Docker host (CI). Use an already restored test image.
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
source "$root/lib/engines/docker.sh"
export B9R_COMPOSE_TEST_IMAGE=${1:?pass a local test image}
scratch=$(mktemp -d)
file="$scratch/compose.yaml"
project="b9r-compose-ci-$$"
cleanup() {
    # Only the uniquely scoped test project, not the managed service projects.
    engine_compose_project '' "$file" "$project" 30s down >/dev/null 2>&1 || :
    rm -rf -- "$scratch"
}
trap cleanup EXIT

# Check the actual plugin understands the gateway-priority declaration before
# using Compose for future services on two existing managed bridges.
cat >"$file" <<'YAML'
services:
  probe:
    image: ${B9R_COMPOSE_TEST_IMAGE}
    networks:
      workspace: {}
      egress:
        gw_priority: 1
networks:
  workspace:
    external: true
    name: b9r-workspaces
  egress:
    external: true
    name: b9r-internet-bridge
YAML
engine_compose_config '' "$file" "$project"

cat >"$file" <<'YAML'
services:
  healthy:
    image: ${B9R_COMPOSE_TEST_IMAGE}
    pull_policy: never
    network_mode: none
    entrypoint: [sleep, "120"]
    healthcheck:
      test: [CMD, "true"]
      interval: 1s
      timeout: 1s
      retries: 2
  unhealthy:
    image: ${B9R_COMPOSE_TEST_IMAGE}
    pull_policy: never
    network_mode: none
    entrypoint: [sleep, "120"]
    healthcheck:
      test: [CMD, "false"]
      interval: 1s
      timeout: 1s
      retries: 2
YAML
engine_compose_config '' "$file" "$project"
engine_compose_up '' "$file" "$project" healthy 15
healthy_id=$(engine_compose_project '' "$file" "$project" 15s ps --all --quiet healthy)
[[ $(docker inspect --format '{{.State.Health.Status}}' "$healthy_id") == healthy ]]
[[ -z $(engine_compose_project '' "$file" "$project" 15s ps --all --quiet unhealthy) ]]
# A running but unhealthy service must not be reported as ready.
if engine_compose_up '' "$file" "$project" unhealthy 15; then
    printf 'Compose incorrectly reported an unhealthy service ready.\n' >&2
    exit 1
fi
unhealthy_id=$(engine_compose_project '' "$file" "$project" 15s ps --all --quiet unhealthy)
[[ $(docker inspect --format '{{.State.Health.Status}}' "$unhealthy_id") == unhealthy ]]
printf 'Compose configuration and live health checks passed.\n'
