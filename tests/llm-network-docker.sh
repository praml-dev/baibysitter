#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
cli="$root/b9r"
fixture="$root/tests/llm-network"
dc() { docker compose -f "$fixture/compose.yaml" "$@"; }

# Run only on a fresh CI runner. Seed setup's actual config with a synthetic
# key and local upstream. Never load a provider account into this test.
[[ ${GITHUB_ACTIONS:-} == true && ${RUNNER_ENVIRONMENT:-} == github-hosted ]]
cd "$root"
source lib/defaults.sh
export B9R_CI_PYTHON_IMAGE
probe_image=$B9R_CI_PYTHON_IMAGE
docker image inspect "$probe_image" >/dev/null 2>&1 || docker pull "$probe_image"
python_probe=$(<"$fixture/probe.py")
docker tag b9r-ci-bootstrap:debian-13-minimal b9r-poc-workspace:ci
sed -i 's/#INSERT_API_KEY_HERE/ci-inference-key/' proxies/cliproxyapi/config-template.yaml
cat "$fixture/provider.yaml" >>proxies/cliproxyapi/config-template.yaml
sudo "$cli" llm-proxy setup --publish none

work_net=$(docker network inspect -f '{{.Id}}' b9r-workspaces)
test "$(docker network inspect -f '{{.Internal}} {{.EnableIPv6}} {{index .Options "com.docker.network.bridge.gateway_mode_ipv4"}}' "$work_net")" = 'true false isolated'
test "$(bash -c 'source lib/engines/docker.sh; engine_ensure_workspace_network')" = "$work_net"

host_ip=$(docker network inspect -f '{{(index .IPAM.Config 0).Gateway}}' b9r-internet-bridge)
python3 -m http.server 18081 --bind "$host_ip" --directory "$fixture" >/dev/null 2>&1 &
host_listener=$!
trap 'kill "$host_listener" 2>/dev/null || :; dc logs --tail 60; dc down' EXIT
dc config --quiet
dc up -d --pull never
workspace=$(dc ps -q workspace)
docker exec "$workspace" /usr/local/bin/b9r-provision-user b9rci 30001 30001
sudo "$cli" llm-proxy setup --publish none
proxy=$(docker inspect -f '{{.Id}}' b9r-proxy-llm)
provider=$(dc ps -q provider)
guest() { docker exec "$workspace" /usr/local/bin/b9r-workspace-helper docker "$@"; }
docker exec "$workspace" /usr/local/bin/b9r-workspace-helper status | grep -Fx ready
# The nested containers only need an HTTP client and TCP probes, not a workspace.
docker save "$probe_image" | docker exec -i "$workspace" /usr/local/bin/b9r-workspace-helper docker load
read -r -d '' probe <<'SH' || :
curl --noproxy '*' -fsS --retry 5 --retry-connrefused --max-time 10 \
  -H 'Authorization: Bearer ci-inference-key' \
  -H 'Content-Type: application/json' \
  --data '{"model":"fixture","messages":[{"role":"user","content":"ping"}]}' \
  http://b9r-proxy-llm:8317/v1/chat/completions | grep -F B9R_POC_OK
for target in "$@"; do
  if nc -z -w 2 "${target%:*}" "${target##*:}"; then
    echo "Forbidden direct connection: $target" >&2
    exit 1
  fi
done
SH
check() {
  local provider_ip proxy_ip host_ip
  provider_ip=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$provider")
  proxy_ip=$(docker inspect -f '{{with index .NetworkSettings.Networks "b9r-workspaces"}}{{.IPAddress}}{{end}}' "$proxy")
  host_ip=$(docker network inspect -f '{{(index .IPAM.Config 0).Gateway}}' b9r-internet-bridge)
  # Positive controls run the exact same TCP probe from an unrestricted network.
  docker run --rm --pull never --network b9r-internet-bridge --entrypoint python "$probe_image" \
    -c "$python_probe" open "$host_ip:18081" "$provider_ip:18080" 1.1.1.1:443
  docker exec "$workspace" bash -ec 'test -z "$(ip -4 route show default)"'
  docker exec --user 30001:30001 "$workspace" bash -euo pipefail -c '
    key=$(</etc/b9r/inference-key)
    printf "header = \"Authorization: Bearer %s\"\n" "$key" |
      curl --disable --config - --noproxy "*" -fsS http://b9r-proxy-llm:8317/v1/models |
      grep -Fq fixture
  '
  docker exec "$workspace" bash -euo pipefail -c "$probe" bash "$host_ip:18081" "$provider_ip:18080" 1.1.1.1:443
  for network in bridge host; do
    guest run --rm --pull never --network "$network" --add-host "b9r-proxy-llm:$proxy_ip" \
      --entrypoint python "$probe_image" -c "$python_probe" isolated "$host_ip:18081" "$provider_ip:18080" 1.1.1.1:443
  done
}
check
sudo "$cli" llm-proxy publish 127.0.0.1:18317
curl --noproxy '*' -fsS -H 'Authorization: Bearer ci-inference-key' http://127.0.0.1:18317/v1/models | grep -F fixture
sudo "$cli" llm-proxy unpublish
proxy=$(docker inspect -f '{{.Id}}' b9r-proxy-llm)
test -z "$(docker port "$proxy")"
status=0
curl --noproxy '*' --max-time 5 -fsS http://127.0.0.1:18317/v1/models || status=$?
test "$status" = 7
# Check that publication did not break inference or add a workspace default route.
docker exec "$workspace" bash -ec 'test -z "$(ip -4 route show default)"'
docker exec "$workspace" bash -euo pipefail -c "$probe"
before=$(docker inspect -f '{{.State.StartedAt}}' "$workspace" "$proxy")
test "$(docker info -f '{{.LiveRestoreEnabled}}')" = false
# CI has already restarted Docker to enable the containerd store and install
# Sysbox. Reset the start-rate counter before our intentional restart.
sudo systemctl reset-failed docker
if ! sudo systemctl restart docker; then
  sudo journalctl -u docker --no-pager -n 100
  exit 1
fi
for id in "$workspace" "$proxy" "$provider"; do
  timeout 45 bash -c 'until [[ $(docker inspect -f "{{.State.Running}}" "$1") == true ]]; do sleep 1; done' bash "$id"
done
mapfile -t started < <(docker inspect -f '{{.State.StartedAt}}' "$workspace" "$proxy")
mapfile -t original <<<"$before"
test "${started[0]}" != "${original[0]}"
test "${started[1]}" != "${original[1]}"
docker exec "$workspace" /usr/local/bin/b9r-workspace-helper status | grep -Fx ready
check
echo 'PASS: proxy to fixture, nested bridge and host modes, and direct-egress denial before and after dockerd restart.'
