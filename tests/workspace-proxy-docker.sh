#!/usr/bin/env bash
# Disposable GitHub Actions runner only. Never run against a development daemon.
set -euo pipefail
[[ ${GITHUB_ACTIONS-} == true && -d ${RUNNER_TEMP-} ]]
export B9R_ENGINE=docker B9R_RUNTIME=builtin B9R_NO_UPDATE_CHECK=1
unset DOCKER_HOST DOCKER_CONTEXT
first=b9r-proxy-ci-first
second=b9r-proxy-ci-second
proxy=b9r-proxy-llm
upstream=b9r-proxy-ci-upstream
account=$(id -u):$(id -g)
base=http://b9r-proxy-llm:8317/v1
scratch=$(mktemp -d "$RUNNER_TEMP/workspace-proxy.XXXXXXXX")
chmod 700 "$scratch"
trap 'rm -rf -- "$scratch"' EXIT
trap 'printf "Workspace proxy CI failed on line %s\n" "$LINENO" >&2' ERR
config_hash() { docker exec "$proxy" sha256sum /data/config.yaml; }
get_key() { ./b9r run --name "$1" --as "$account" -- cat /etc/b9r/inference-key; }
http_status() {
    local name=$1 key=$2
    shift 2
    if [[ -n $key ]]; then printf 'header = "Authorization: Bearer %s"\n' "$key"; fi |
        ./b9r run --name "$name" --as "$account" -- curl --config - --noproxy '*' \
            -sS --max-time 10 -o /dev/null -w '%{http_code}' "$@"
}
assert_auth() {
    test -n "$(./b9r run --name "$1" -- dig +short b9r-proxy-llm A)"
    test "$(http_status "$1" "$2" "$base/models")" = 200
    test "$(http_status "$1" '' "$base/models")" = 401
    test "$(http_status "$1" not-a-ci-workspace-key "$base/models")" = 401
}

# Creation before opt-in works without a proxy or a guest key.
./b9r create debian-13 as "$first"
./b9r run --name "$first" -- test ! -e /etc/b9r/inference-key
test -z "$(docker ps -a --filter "name=^/$proxy$" --quiet)"
./b9r llm-proxy setup --publish none
first_id=$(docker inspect --format '{{.Id}}' "$first")
key1=$(get_key "$first")
[[ $key1 =~ ^b9r-ws\.$first\.$first_id\.[a-f0-9]{64}$ ]]

# Add an independent operator key and a synthetic provider-state sentinel.
docker exec "$proxy" bash -ec '
    sed -i "/^  api-keys:/a\\    - ci-independent-inference-key" /data/config.yaml
    printf "synthetic-provider-state\n" >/data/auth/ci-sentinel
'
docker restart "$proxy" >/dev/null
./b9r llm-proxy setup
./b9r create debian-13 as "$second"
key2=$(get_key "$second")
test "$key1" != "$key2"
for name in "$first" "$second"; do
    test "$(./b9r run --name "$name" --as "$account" -- stat -c '%u:%g:%a' /etc/b9r/inference-key)" = "$account:600"
done
test -z "$(docker port "$proxy")"
assert_auth "$first" "$key1"
assert_auth "$second" "$key2"
test "$(http_status "$first" ci-independent-inference-key "$base/models")" = 200
for path in /management.html /v0/management/config /v8/management/config; do
    test "$(http_status "$second" "$key2" "${base%/v1}$path")" = 404
done

baseline=$(config_hash)
./b9r llm-proxy setup
./b9r setup --check
./b9r diag
test "$(config_hash)" = "$baseline"
test "$(get_key "$first")" = "$key1"
test "$(get_key "$second")" = "$key2"
echo 'Two independent keys authenticate over workspace DNS without host publication; probes and repeat setup are read-only.'

# Recreate the proxy while both workspaces retain their original credential.
proxy_id=$(docker inspect --format '{{.Id}}' "$proxy")
docker rm -f "$proxy" >/dev/null
./b9r llm-proxy setup --publish none
test "$(docker inspect --format '{{.Id}}' "$proxy")" != "$proxy_id"
test -z "$(docker port "$proxy")"
test "$(config_hash)" = "$baseline"
docker exec "$proxy" grep -Fxq synthetic-provider-state /data/auth/ci-sentinel
assert_auth "$first" "$key1"
assert_auth "$second" "$key2"
echo 'DNS and both keys survive proxy recreation.'

# Usage verification only: a synthetic OpenAI-compatible provider on the same
# disposable bridge, and a synthetic local management password, not a login.
fixture=$(cat <<'PYTHON'
import json
from http.server import BaseHTTPRequestHandler, HTTPServer

class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        if self.path != '/v1/chat/completions' or self.headers.get('Authorization') != 'Bearer ci-upstream-only':
            self.send_error(400)
            return
        self.rfile.read(int(self.headers['Content-Length']))
        body = json.dumps({
            'id': 'ci', 'object': 'chat.completion', 'created': 1, 'model': 'ci-model',
            'choices': [{'index': 0, 'message': {'role': 'assistant', 'content': 'fixture'}, 'finish_reason': 'stop'}],
            'usage': {'prompt_tokens': 3, 'completion_tokens': 2, 'total_tokens': 5}
        }).encode()
        self.send_response(200)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

HTTPServer(('0.0.0.0', 8080), Handler).serve_forever()
PYTHON
)
# The here-document is read by cat; no host files or credentials are mounted.
docker run -d --name "$upstream" --network b9r-workspaces python:3.12-alpine \
    python -c "$fixture" >/dev/null
{
    printf '\n'
    cat <<'YAML'
observability:
  usage:
    usage-statistics-enabled: true
api-keys:
  openai-compatibility:
    - name: ci-provider
      base-url: http://b9r-proxy-ci-upstream:8080/v1
      keys:
        - api-key: ci-upstream-only
      models:
        - name: ci-model
YAML
} | docker exec -i "$proxy" bash -ec '
    sed -i '\''s/^  secret-key: ""$/  secret-key: "ci-management-only"/'\'' /data/config.yaml
    cat >>/data/config.yaml
'
docker restart "$proxy" >/dev/null
./b9r llm-proxy setup
for name in "$first" "$second"; do
    key=$(get_key "$name")
    test "$(http_status "$name" "$key" -H 'Content-Type: application/json' --data \
        '{"model":"ci-model","messages":[{"role":"user","content":"synthetic"}]}' "$base/chat/completions")" = 200
done
# Queue reads consume records. Collect them without dumping raw bearer values.
for attempt in {1..10}; do
    docker exec "$proxy" timeout 5s bash -ec '
        exec 8<>/dev/tcp/127.0.0.1/8317
        printf "GET /v0/management/usage-queue?count=20 HTTP/1.0\r\nAuthorization: Bearer ci-management-only\r\n\r\n" >&8
        cat <&8
    ' >"$scratch/queue-$attempt"
    if { printf '%s\n' "$key1" "$key2"; } | python3 -c '
import json, pathlib, sys
keys = set(sys.stdin.read().splitlines())
seen = set()
for path in pathlib.Path(sys.argv[1]).glob("queue-*"):
    header, body = path.read_bytes().split(b"\r\n\r\n", 1)
    assert header.splitlines()[0].split()[1] == b"200"
    for record in json.loads(body):
        if record.get("model") == "ci-model" and record.get("tokens", {}).get("total_tokens") == 5:
            seen.add(record.get("api_key"))
sys.exit(0 if keys <= seen else 1)
' "$scratch"; then break; fi
    test "$attempt" -lt 10
    sleep 1
done
echo 'Pinned CLIProxyAPI returned distinct per-key usage records for both synthetic completions.'

./b9r rm --name "$first"
test "$(http_status "$second" "$key1" "$base/models")" = 401
assert_auth "$second" "$key2"
./b9r create debian-13 as "$first"
test "$(docker inspect --format '{{.Id}}' "$first")" != "$first_id"
new_key=$(get_key "$first")
test "$new_key" != "$key1"
assert_auth "$first" "$new_key"
test "$(http_status "$first" "$key1" "$base/models")" = 401
test "$(http_status "$first" ci-independent-inference-key "$base/models")" = 200
test -z "$(docker port "$proxy")"
echo 'Removal revokes the old key; name reuse receives a different key without affecting the other workspace.'
