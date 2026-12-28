#!/usr/bin/env bash
# Disposable GitHub Actions runner only. Never run against a development daemon.
set -euo pipefail
[[ ${GITHUB_ACTIONS-} == true && -d ${RUNNER_TEMP-} ]]
export B9R_ENGINE=docker B9R_RUNTIME=builtin B9R_NO_UPDATE_CHECK=1
unset DOCKER_HOST DOCKER_CONTEXT
source lib/defaults.sh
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
# Also exercise noninteractive, non-root exec: no profile or nvm sourcing needed.
./b9r run --name "$name" --as "$account" -- node --version
./b9r run --name "$name" --as "$account" -- npm --version
./b9r run --name "$name" --as "$account" -- pi --version
./b9r run --name "$name" --as "$account" -- codex --version
test -z "$(docker ps -a --filter "name=^/$proxy$" --quiet)"
if ! shell_run "$scratch/no-proxy.log" \
    'set -e' 'test "$(id -u)" -ne 0' \
    'test ! -e /etc/b9r/inference-key' 'test -z "${B9R_LLM_API_KEY-}"' \
    'node --version' 'npm --version' 'test "$(node -p process.versions.node | cut -d. -f1)" = 24' \
    'test "$(readlink /opt/nvm/current)" = "versions/node/$(node --version)"' \
    'test "$(readlink -f "$(npm root -g)")" = "$(readlink -f /opt/nvm/current/lib/node_modules)"' 'pi --version' 'command -v fd' 'command -v rg' \
    'test -z "${CODEX_HOME-}${CODEX_API_KEY-}${OPENAI_API_KEY-}"' \
    'test ! -e "$HOME/.codex/auth.json"; test -f "$HOME/.codex/config.toml"' \
    'test -z "${ANTHROPIC_AUTH_TOKEN-}${ANTHROPIC_API_KEY-}${ANTHROPIC_BASE_URL-}"' \
    'test ! -e "$HOME/.claude/.credentials.json"' \
    'for name in subagent webfetch websearch; do test -r "$HOME/.pi/agent/npm/node_modules/@pi-plugins/$name/package.json"; done' \
    'codex --version' 'codex --help >/dev/null' 'test ! -e "$HOME/.codex/auth.json"' \
    'claude --version' 'claude --help >/dev/null' 'test ! -e "$HOME/.claude/.credentials.json"' \
    'test ! -e /bootstrap.sh; test -x /usr/local/bin/b9r-image; test -x /etc/b9r/image.d/30-pi; test "$(stat -c %a /usr/local/bin/b9r-dind)" = 755; test "$(readlink /run/docker.sock)" = /run/b9r-dind/docker.sock' \
    'test -f "$HOME/.pi/agent/auth.json"; test "$(stat -c %a "$HOME/.pi/agent/auth.json")" = 600' \
    'exit 0'; then
    printf 'CLI smoke test without proxy failed for %s\n' "$image" >&2
    cat "$scratch/no-proxy.log" >&2
    exit 1
fi
grep -E 'codex-cli [0-9]' "$scratch/no-proxy.log"
grep -E '[0-9].*\(Claude Code\)' "$scratch/no-proxy.log"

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
        model = data.get('model')
        pi_ok = model == 'gpt-4.1' and expected_tools <= tools
        codex_ok = model == 'gpt-5.3-codex'
        claude_ok = model == 'claude-sonnet-4-5'
        if not (path_ok and auth_ok and (pi_ok or codex_ok or claude_ok)):
            print(f'Agent request rejected: path_ok={path_ok} auth_ok={auth_ok} pi_ok={pi_ok} '
                  f'codex_ok={codex_ok} claude_ok={claude_ok} '
                  f'missing={sorted(expected_tools - tools)} tools={sorted(tools)}')
            self.send_error(400)
            return
        agent = 'Pi' if pi_ok else 'Codex' if codex_ok else 'Claude'
        marker = {'Pi': 'b9r-pi-fixture-ok', 'Codex': 'b9r-codex-fixture-ok',
                  'Claude': 'b9r-claude-fixture-ok'}[agent]
        self.send_response(200)
        self.send_header('Content-Type', 'text/event-stream')
        self.end_headers()
        for delta, reason in [({'role': 'assistant', 'content': marker}, None), ({}, 'stop')]:
            chunk = {'id': 'ci-' + agent.lower(), 'object': 'chat.completion.chunk', 'created': 1, 'model': model,
                     'choices': [{'index': 0, 'delta': delta, 'finish_reason': reason}]}
            self.wfile.write(f'data: {json.dumps(chunk)}\n\n'.encode())
        self.wfile.write(b'data: [DONE]\n\n')
        print(f'{agent} streaming inference verified')

HTTPServer(('0.0.0.0', 8080), Handler).serve_forever()
PYTHON
)
docker run -d --name "$upstream" --network b9r-internet-bridge "$B9R_CI_PYTHON_IMAGE" \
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
        - name: gpt-5.3-codex
        - name: claude-sonnet-4-5
YAML
docker restart "$proxy" >/dev/null
./b9r llm-proxy setup

# Only disposable CI credentials exist here; redact them before printing a
# failed transcript. Never dump a live authorization header or request body.
show_agent_failure() {
    B9R_CI_WORKSPACE_KEY="$key" python3 - "$1" <<'PYTHON'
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

# Disable automatic package downloads on Pi's first session. The extension
# files must already exist in the fresh user's skeleton-derived home.
if ! shell_run "$scratch/pi.log" \
    'set -e' \
    'test "$B9R_LLM_API_KEY" = "$(< /etc/b9r/inference-key)"' \
    'test -z "${PI_CODING_AGENT_DIR-}"' \
    'test "$(node -p '\''require(process.env.HOME + "/.pi/agent/auth.json").openai.key'\'')" = '\''$B9R_LLM_API_KEY'\''' \
    'PI_OFFLINE=1 pi --provider openai --model gpt-4.1 --no-session --print workspace-pi-smoke' \
    'test "$(stat -c %a "$HOME/.pi/agent/auth.json")" = 600' \
    '! grep -rFqf /etc/b9r/inference-key "$HOME/.pi/agent"' ; then
    show_agent_failure "$scratch/pi.log"
    exit 1
fi
if ! grep -Eq '^b9r-pi-fixture-ok[[:space:]]*$' "$scratch/pi.log"; then
    show_agent_failure "$scratch/pi.log"
    exit 1
fi
docker logs "$upstream" | grep -Fxq 'Pi streaming inference verified'

# Codex uses the static provider and the same workspace key. The synthetic
# model is selected explicitly; no real provider login or agent tool is used.
if ! shell_run "$scratch/codex.log" \
    'set -e' 'test "$B9R_LLM_API_KEY" = "$(< /etc/b9r/inference-key)"' \
    'codex exec --skip-git-repo-check --ephemeral --sandbox read-only -m gpt-5.3-codex -o "$HOME/codex-smoke.txt" "Reply with b9r-codex-fixture-ok"' \
    'test "$(cat "$HOME/codex-smoke.txt")" = b9r-codex-fixture-ok' \
    'test ! -e "$HOME/.codex/auth.json"' \
    '! grep -rFqf /etc/b9r/inference-key "$HOME/.codex"'; then
    show_agent_failure "$scratch/codex.log"
    exit 1
fi
docker logs "$upstream" | grep -Fxq 'Codex streaming inference verified'

# Claude Code uses the workspace key as a Bearer token against the Anthropic
# Messages endpoint; CLIProxyAPI translates it to the synthetic upstream.
if ! shell_run "$scratch/claude.log" \
    'set -e' 'test "$B9R_LLM_API_KEY" = "$(< /etc/b9r/inference-key)"' \
    'test "$ANTHROPIC_BASE_URL" = http://b9r-proxy-llm:8317' \
    'test "$ANTHROPIC_AUTH_TOKEN" = "$B9R_LLM_API_KEY"' \
    'CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 claude --bare -p --model claude-sonnet-4-5 "Reply with b9r-claude-fixture-ok" >"$HOME/claude-smoke.txt"' \
    'test "$(cat "$HOME/claude-smoke.txt")" = b9r-claude-fixture-ok' \
    'test ! -e "$HOME/.claude/.credentials.json"' \
    'if test -d "$HOME/.claude"; then ! grep -rFqf /etc/b9r/inference-key "$HOME/.claude"; fi' \
    'if test -f "$HOME/.claude.json"; then ! grep -Fqf /etc/b9r/inference-key "$HOME/.claude.json"; fi'; then
    show_agent_failure "$scratch/claude.log"
    exit 1
fi
docker logs "$upstream" | grep -Fxq 'Claude streaming inference verified'
test -z "$(docker port "$proxy")$(docker port "$upstream")"
for agent in pi codex claude; do
    ./b9r run --name "$name" --as "$account" -- sh -c '! grep -Fqf /etc/b9r/inference-key' <"$scratch/$agent.log"
done
echo "$image: Pi loaded preinstalled subagent, web_fetch, web_search and CodeMode; Pi, Codex and Claude completed authenticated streaming inference."
