#!/usr/bin/env bash
# Disposable GitHub Actions runner only. Never run against a development daemon.
set -euo pipefail
[[ ${GITHUB_ACTIONS-} == true && -d ${RUNNER_TEMP-} ]]
export B9R_ENGINE=docker B9R_RUNTIME=builtin B9R_NO_UPDATE_CHECK=1
unset DOCKER_HOST DOCKER_CONTEXT
image=$1
name=b9r-pi-ci
proxy=b9r-proxy-llm
upstream=b9r-pi-upstream
scratch=$(mktemp -d "$RUNNER_TEMP/workspace-pi.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
trap 'printf "Workspace Pi CI (%s) failed on line %s\n" "$image" "$LINENO" >&2' ERR

shell_run() {
    local log=$1
    shift
    printf '%s\n' 'stty -echo' "$@" 'exit $?' |
        TERM=xterm script -qefc './b9r shell --name b9r-pi-ci' /dev/null >"$log" 2>&1
}
expect_failure() {
    local kind=$1 message=$2 status=0
    shell_run "$scratch/$kind.log" 'pi --no-session --print synthetic' || status=$?
    printf '%s: Pi exited %s\n' "$kind" "$status"
    test "$status" = 1
    grep -Fq "$message" "$scratch/$kind.log"
}

# A warm builder must resolve Pi and skills again, not reuse that layer.
for attempt in first second; do
    ./b9r create "$image" as "$name" 2>&1 | tee "$scratch/build-$attempt.log"
    grep -Eq 'Workspace tooling: Pi [^ ]+; skills main archive sha256:[0-9a-f]{64}' "$scratch/build-$attempt.log"
    if [[ $attempt == first ]]; then ./b9r rm --name "$name"; fi
done
expect_failure missing-key "No usable workspace key at /etc/b9r/inference-key. Run 'b9r llm-proxy setup'"
./b9r llm-proxy setup --publish none
test -z "$(docker port "$proxy")"
expect_failure empty-catalog 'CLIProxyAPI advertised no usable model IDs'

# Synthetic credentials and provider only. Require the exact model and a real
# Pi request containing the registered tool and skill metadata before replying.
fixture=$(cat <<'PYTHON'
import json
from http.server import BaseHTTPRequestHandler, HTTPServer

class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        data = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        tools = {tool['function']['name'] for tool in data.get('tools', [])}
        system = '\n'.join(msg['content'] for msg in data['messages'] if msg['role'] in ('system', 'developer'))
        checks = {
            'route and auth': self.path == '/v1/chat/completions' and self.headers.get('Authorization') == 'Bearer ci-upstream-only',
            'streaming selected model': data.get('stream') is True and data.get('model') == 'ci-pi-first',
            'Pi prompt': data['messages'][-1]['content'] == 'workspace-pi-smoke' or
                data['messages'][-1]['content'] == [{'type': 'text', 'text': 'workspace-pi-smoke'}],
            'extensions loaded': {'subagent', 'web_fetch', 'web_search'} <= tools,
            'skills loaded': all(f'/opt/b9r-pi/skills/{skill}/SKILL.md' in system
                                 for skill in ('at-a-glance', 'git-workflow', 'verify')),
        }
        if not all(checks.values()):
            print('Failed fixture assertions:', ', '.join(k for k, ok in checks.items() if not ok))
            self.send_error(400)
            return
        self.send_response(200)
        self.send_header('Content-Type', 'text/event-stream')
        self.end_headers()
        for delta, reason in [({'role': 'assistant', 'content': 'b9r-pi-fixture-ok'}, None), ({}, 'stop')]:
            chunk = {'id': 'ci', 'object': 'chat.completion.chunk', 'created': 1, 'model': 'ci-pi-first',
                     'choices': [{'index': 0, 'delta': delta, 'finish_reason': reason}]}
            self.wfile.write(f'data: {json.dumps(chunk)}\n\n'.encode())
        self.wfile.write(b'data: [DONE]\n\n')
        print('Streaming request verified: selected model, loaded tools and skills')

HTTPServer(('0.0.0.0', 8080), Handler).serve_forever()
PYTHON
)
docker run -d --name "$upstream" --network b9r-workspaces python:3.12-alpine \
    python -u -c "$fixture" >/dev/null
# Load the fixture into the existing, unpublished proxy (no management API).
docker exec -i "$proxy" sh -c 'cat >> /data/config.yaml' <<'YAML'

api-keys:
  openai-compatibility:
    - name: ci-provider
      base-url: http://b9r-pi-upstream:8080/v1
      keys:
        - api-key: ci-upstream-only
      models:
        - name: ci-pi-second
        - name: ci-pi-first
YAML
docker restart "$proxy" >/dev/null
./b9r llm-proxy setup

docker stop "$proxy" >/dev/null
expect_failure missing-proxy "Cannot reach b9r-proxy-llm:8317. Check 'b9r llm-proxy status'"
./b9r llm-proxy setup

# Existing user config is not the workspace profile, even on first launch.
if ! shell_run "$scratch/pi.log" \
    'set -e; [[ $(id -u) != 0 && $HOME == "$PWD" && -t 0 ]]' \
    '[[ $(node --version) == v22.24.0 && $(npm --version) == 10.9.9 ]]' \
    'version=$(pi --version); [[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+ && $version == "$(pi-upstream --version)" ]]' \
    '[[ $(stat -c "%u:%a" /etc/b9r/inference-key) == "$(id -u):600" ]]' \
    'mkdir -p ~/.pi/agent; printf "%s\n" "{\"defaultProvider\":\"unused\"}" >~/.pi/agent/settings.json' \
    'pi --no-session --print workspace-pi-smoke' \
    '[[ $(<~/.pi/agent/settings.json) == "{\"defaultProvider\":\"unused\"}" ]]' \
    '! grep -rFqf /etc/b9r/inference-key ~/.b9r/pi' ; then
    # Do not dump guest output on failures; it could contain confidential data.
    docker logs "$upstream" >&2
    exit 1
fi
grep -Eq '^b9r-pi-fixture-ok[[:space:]]*$' "$scratch/pi.log"
docker logs "$upstream" | grep -Fxq 'Streaming request verified: selected model, loaded tools and skills'
test -z "$(docker port "$proxy")$(docker port "$upstream")"
# Compare without returning the workspace key to the host or printing it.
./b9r run --name "$name" --as "$(id -u):$(id -g)" -- \
    sh -c '! grep -Fqf /etc/b9r/inference-key' <"$scratch/pi.log"
echo "$image: Pi launched via b9r shell as non-root; loaded all three extensions and Praml Dev skills; authenticated streaming request through the unpublished proxy."
