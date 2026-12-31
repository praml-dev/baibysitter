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

# Verify the shared workspace declaration is usable with the actual plugin.
export B9R_WS_NAME=b9r-compose-example
export B9R_WS_RUNTIME=runc B9R_WS_IMAGE="$B9R_COMPOSE_TEST_IMAGE"
export B9R_WS_USER=fixture:1000:1000 B9R_WS_RECIPE=debian-13
workspace_file="$root/images/workspace-compose.yaml"
engine_compose_config '' "$workspace_file" "$project"
engine_compose_project '' "$workspace_file" "$project" 15s config --format json >"$scratch/workspace.json"
python3 - "$scratch/workspace.json" <<'PYCODE'
import json, sys
with open(sys.argv[1]) as f:
    config = json.load(f)
service = config['services']['workspace']
assert service['runtime'] == 'runc'
assert service['container_name'] == 'b9r-compose-example'
assert service['hostname'] == 'b9r-compose-example'
assert service['labels']['dev.baibysitter.managed'] == 'true'
assert service['environment']['http_proxy'] == 'http://b9r-proxy-http:3128'
assert config['networks']['workspace']['external'] is True
assert config['networks']['workspace']['name'] == 'b9r-workspaces'
PYCODE

# Render the declarations used at runtime. Only the separate relay publishes a host port.
export B9R_CLIPROXY_IMAGE="$B9R_COMPOSE_TEST_IMAGE"
export B9R_RELAY_IMAGE=b9r-ci-relay:test B9R_RELAY_BIND=127.0.0.1:18317 B9R_RELAY_TARGET=b9r-proxy-llm
proxy_file="$root/proxies/cliproxyapi/compose.yaml"
relay_file="$root/proxies/cliproxyapi/compose-relay.yaml"
engine_compose_project '' "$proxy_file" "$project" 15s config --format json >"$scratch/proxy.json"
engine_compose_project '' "$relay_file" "$project-relay" 15s config --format json >"$scratch/relay.json"
python3 - "$scratch/proxy.json" "$scratch/relay.json" <<'PYCODE'
import json, os, sys
with open(sys.argv[1]) as f:
    config = json.load(f)
service = config['services']['cliproxyapi']
assert service['image'] == os.environ['B9R_COMPOSE_TEST_IMAGE']
assert service['container_name'] == 'b9r-proxy-llm'
assert 'ports' not in service
assert service['networks']['egress']['gw_priority'] == 1
assert config['volumes']['proxy-data']['external'] is True
assert config['volumes']['proxy-data']['name'] == 'b9r-proxy-llm-data'
with open(sys.argv[2]) as f:
    relay = json.load(f)['services']['relay']
assert relay['image'] == 'b9r-ci-relay:test'
assert len(relay['ports']) == 1
assert relay['ports'][0]['host_ip'] == '127.0.0.1'
assert str(relay['ports'][0]['published']) == '18317'
assert relay['ports'][0]['target'] == 8317
assert relay['ports'][0]['protocol'] == 'tcp'
assert relay['networks']['egress']['gw_priority'] == 1
PYCODE

# Validate the actual managed Squid service without starting or replacing it.
squid_file="$root/proxies/squid/compose.yaml"
engine_compose_cli '' 15s --project-name "$project" --project-directory "$root/proxies/squid" \
    --env-file /dev/null --file "$squid_file" config --format json >"$scratch/squid.json"
python3 - "$scratch/squid.json" "$root/proxies/squid/config" <<'PYCODE'
import json, sys
with open(sys.argv[1]) as f:
    config = json.load(f)
service = config['services']['squid']
assert service['image'].startswith('docker.io/ubuntu/squid:')
assert service['pull_policy'] == 'missing'
assert service['container_name'] == 'b9r-proxy-http'
assert service['restart'] == 'unless-stopped'
assert 'ports' not in service
assert service['networks']['egress']['gw_priority'] == 1
assert set(service['networks']) == {'workspace', 'egress'}
assert config['networks']['workspace']['external'] is True
assert config['networks']['workspace']['name'] == 'b9r-workspaces'
assert config['networks']['egress']['external'] is True
assert config['networks']['egress']['name'] == 'b9r-internet-bridge'
assert len(service['volumes']) == 1
volume = service['volumes'][0]
assert volume['type'] == 'bind'
assert volume['source'] == sys.argv[2]
assert volume['target'] == '/etc/squid'
assert volume['read_only'] is True
assert not volume.get('bind', {}).get('create_host_path', False)
assert not config.get('volumes')
assert not service.get('build')
assert not service.get('entrypoint')
assert not service.get('command')
assert not service.get('healthcheck')
PYCODE

printf 'Compose configuration checks passed.\n'
