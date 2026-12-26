#!/usr/bin/env bash
# Disposable GitHub Actions runner only. Never run against a development daemon.
set -euo pipefail
[[ ${GITHUB_ACTIONS-} == true && -d ${RUNNER_TEMP-} ]]
export B9R_ENGINE=docker B9R_RUNTIME=builtin B9R_NO_UPDATE_CHECK=1
unset DOCKER_HOST DOCKER_CONTEXT
image=${1:?workspace image required}
name=b9r-pi-ci
proxy=b9r-proxy-llm
upstream=b9r-pi-upstream
account=$(id -u):$(id -g)
base=http://b9r-proxy-llm:8317/v1
scratch=$(mktemp -d "$RUNNER_TEMP/workspace-pi.XXXXXXXX")
chmod 700 "$scratch"
cleanup() {
    ./b9r rm --name "$name" >/dev/null 2>&1 || :
    docker rm -f "$upstream" >/dev/null 2>&1 || :
    rm -rf -- "$scratch"
}
trap cleanup EXIT
trap 'printf "Workspace Pi CI (%s) failed on line %s\n" "$image" "$LINENO" >&2' ERR

shell_run() {
    local log=$1
    shift
    printf '%s\n' 'stty -echo' "$@" 'exit $?' |
        TERM=xterm script -qefc "./b9r shell --name $name" /dev/null >"$log" 2>&1
}

./b9r create "$image" as "$name"
test -z "$(docker ps -a --filter "name=^/$proxy$" --quiet)"
if ! shell_run "$scratch/no-proxy.log" \
    'set -e' 'test "$(id -u)" -ne 0' \
    'test ! -e /etc/b9r/inference-key' 'test -z "${B9R_LLM_API_KEY-}"' \
    'node --version' 'npm --version' 'pi --version' \
    'test ! -e "$HOME/.b9r/pi/models.json"' 'exit 0'; then
    printf 'Pi without proxy failed for %s\n' "$image" >&2
    exit 1
fi

./b9r llm-proxy setup --publish none
key=$(./b9r run --name "$name" --as "$account" -- cat /etc/b9r/inference-key)
test -n "$key"
test "$(./b9r run --name "$name" --as "$account" -- stat -c '%u:%a' /etc/b9r/inference-key)" = "${account%:*}:600"
test -z "$(docker port "$proxy")"

fixture=$(cat <<'PYTHON'
import json
from http.server import BaseHTTPRequestHandler, HTTPServer

class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        data = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        if self.path != '/v1/chat/completions' or self.headers.get('Authorization') != 'Bearer ci-upstream-only' or data.get('model') != 'ci-model':
            self.send_error(400)
            return
        self.send_response(200)
        self.send_header('Content-Type', 'text/event-stream')
        self.end_headers()
        for delta, reason in [({'role': 'assistant', 'content': 'b9r-pi-fixture-ok'}, None), ({}, 'stop')]:
            chunk = {'id': 'ci', 'object': 'chat.completion.chunk', 'created': 1, 'model': 'ci-model',
                     'choices': [{'index': 0, 'delta': delta, 'finish_reason': reason}]}
            self.wfile.write(f'data: {json.dumps(chunk)}\n\n'.encode())
        self.wfile.write(b'data: [DONE]\n\n')
        print('Pi streaming inference verified')

HTTPServer(('0.0.0.0', 8080), Handler).serve_forever()
PYTHON
)
docker run -d --name "$upstream" --network b9r-workspaces python:3.12-alpine \
    python -u -c "$fixture" >/dev/null
cat <<'YAML' | docker exec -i "$proxy" bash -ec 'cat >>/data/config.yaml'

api-keys:
  openai-compatibility:
    - name: ci-provider
      base-url: http://b9r-pi-upstream:8080/v1
      keys:
        - api-key: ci-upstream-only
      models:
        - name: ci-model
YAML
docker restart "$proxy" >/dev/null
./b9r llm-proxy setup

if ! shell_run "$scratch/pi.log" \
    'set -e' \
    'test "$B9R_LLM_API_KEY" = "$(< /etc/b9r/inference-key)"' \
    'test "$PI_CODING_AGENT_DIR" = "$HOME/.b9r/pi"' \
    'mkdir -p "$HOME/.pi/agent"; printf "%s\\n" "{\"defaultProvider\":\"untouched\"}" >"$HOME/.pi/agent/settings.json"' \
    'pi --no-session --print workspace-pi-smoke' \
    'test "$(< "$HOME/.pi/agent/settings.json")" = "{\"defaultProvider\":\"untouched\"}"' \
    'node -e '\''const fs=require("node:fs"); const p=process.env.PI_CODING_AGENT_DIR; const m=JSON.parse(fs.readFileSync(`${p}/models.json`)); const s=JSON.parse(fs.readFileSync(`${p}/settings.json`)); if (m.providers["b9r-proxy"].apiKey !== "$B9R_LLM_API_KEY" || m.providers["b9r-proxy"].models.map(x=>x.id).join() !== "ci-model" || s.defaultProvider !== "b9r-proxy" || s.defaultModel !== "ci-model") process.exit(1);'\''' \
    'test "$(stat -c %a "$PI_CODING_AGENT_DIR/models.json")" = 600' \
    '! grep -rFqf /etc/b9r/inference-key "$PI_CODING_AGENT_DIR"' ; then
    docker logs "$upstream" >&2
    exit 1
fi
grep -Eq '^b9r-pi-fixture-ok[[:space:]]*$' "$scratch/pi.log"
docker logs "$upstream" | grep -Fxq 'Pi streaming inference verified'
test -z "$(docker port "$proxy")$(docker port "$upstream")"
./b9r run --name "$name" --as "$account" -- sh -c '! grep -Fqf /etc/b9r/inference-key' <"$scratch/pi.log"
echo "$image: b9r shell exported the per-workspace key, provisioned Pi's env-interpolated model catalog, and completed authenticated streaming inference without changing ~/.pi/agent."