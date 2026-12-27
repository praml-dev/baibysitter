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
    'node --version' 'npm --version' 'pi --version' 'command -v fd' 'command -v rg' \
    'test -z "${CODEX_HOME-}${CODEX_API_KEY-}${OPENAI_API_KEY-}"' \
    'test ! -e "$HOME/.codex/auth.json"; test ! -e "$HOME/.codex/config.toml"' \
    'codex --version' 'codex --help >/dev/null' 'test ! -e "$HOME/.codex/auth.json"' \
    'test ! -e /bootstrap.sh; test "$(stat -c %a /usr/local/bin/b9r-dind)" = 755; test "$(readlink /run/docker.sock)" = /run/b9r-dind/docker.sock' \
    'test -f "$HOME/.pi/agent/auth.json"; test "$(stat -c %a "$HOME/.pi/agent/auth.json")" = 600' \
    'exit 0'; then
    printf 'CLI smoke test without proxy failed for %s\n' "$image" >&2
    cat "$scratch/no-proxy.log" >&2
    exit 1
fi
grep -E 'codex-cli [0-9]' "$scratch/no-proxy.log"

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
        tools = {definition['name'] for tool in data.get('tools', [])
                 for definition in (tool.get('function'), tool.get('custom'))
                 if definition and 'name' in definition}
        expected_tools = {'subagent', 'web_fetch', 'web_search', 'codemode'}
        path_ok = self.path == '/v1/chat/completions'
        auth_ok = self.headers.get('Authorization') == 'Bearer ci-upstream-only'
        model_ok = data.get('model') == 'gpt-4.1'
        if not (path_ok and auth_ok and model_ok and expected_tools <= tools):
            print(f'Pi request rejected: path_ok={path_ok} auth_ok={auth_ok} model_ok={model_ok} '
                  f'missing={sorted(expected_tools - tools)} tools={sorted(tools)}')
            self.send_error(400)
            return
        self.send_response(200)
        self.send_header('Content-Type', 'text/event-stream')
        self.end_headers()
        for delta, reason in [({'role': 'assistant', 'content': 'b9r-pi-fixture-ok'}, None), ({}, 'stop')]:
            chunk = {'id': 'ci', 'object': 'chat.completion.chunk', 'created': 1, 'model': 'gpt-4.1',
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
        - name: gpt-4.1
YAML
docker restart "$proxy" >/dev/null
./b9r llm-proxy setup

# Only disposable CI credentials exist here; redact them before printing a
# failed transcript. Never dump a live authorization header or request body.
show_pi_failure() {
    B9R_CI_WORKSPACE_KEY="$key" python3 - "$scratch/pi.log" <<'PYTHON'
import os
import pathlib
import sys

log = pathlib.Path(sys.argv[1]).read_text(errors='replace')
for value in (os.environ['B9R_CI_WORKSPACE_KEY'], 'ci-upstream-only'):
    if value:
        log = log.replace(value, '[redacted]')
print(log[-16000:], file=sys.stderr)
PYTHON
    docker logs "$upstream" >&2
}

# The PTY is intentional, but npm's first-start spinner can prefix the model
# answer with terminal escape sequences. Disable npm progress for this test
# invocation only; keep the exact response-line and upstream tool checks.
if ! shell_run "$scratch/pi.log" \
    'set -e' \
    'test "$B9R_LLM_API_KEY" = "$(< /etc/b9r/inference-key)"' \
    'test -z "${PI_CODING_AGENT_DIR-}"' \
    'test "$(node -p '\''require(process.env.HOME + "/.pi/agent/auth.json").openai.key'\'')" = '\''$B9R_LLM_API_KEY'\''' \
    'npm_config_progress=false npm_config_color=false pi --provider openai --model gpt-4.1 --no-session --print workspace-pi-smoke' \
    'test "$(stat -c %a "$HOME/.pi/agent/auth.json")" = 600' \
    '! grep -rFqf /etc/b9r/inference-key "$HOME/.pi/agent"' ; then
    show_pi_failure
    exit 1
fi
if ! grep -Eq '^b9r-pi-fixture-ok[[:space:]]*$' "$scratch/pi.log"; then
    show_pi_failure
    exit 1
fi
docker logs "$upstream" | grep -Fxq 'Pi streaming inference verified'
test -z "$(docker port "$proxy")$(docker port "$upstream")"
./b9r run --name "$name" --as "$account" -- sh -c '! grep -Fqf /etc/b9r/inference-key' <"$scratch/pi.log"
echo "$image: Pi loaded subagent, web_fetch, web_search and CodeMode and completed authenticated streaming inference."
