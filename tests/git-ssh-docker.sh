#!/usr/bin/env bash
# Run only on a disposable GitHub Actions Docker runner.
set -euo pipefail
[[ ${GITHUB_ACTIONS-} == true && -d ${RUNNER_TEMP-} ]]
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
export B9R_ROOT="$root" B9R_ENGINE=docker B9R_RUNTIME=runc
unset DOCKER_HOST DOCKER_CONTEXT
source "$root/lib/engines/docker.sh"
tmp=$(mktemp -d "$RUNNER_TEMP/git-ssh.XXXXXXXX")
compose=(docker compose -p b9r-git-ssh -f "$root/proxies/git-ssh/compose.yaml")
upstream=b9r-git-upstream-fixture
fixture=b9r-git-ssh-fixture
export B9R_WORKSPACE_NAME=b9r-git-ssh-workspace B9R_WORKSPACE_MODE=create
uid=$(id -u)
gid=$(id -g)
export B9R_GIT_RELAY_UID=$uid B9R_GIT_RELAY_GID=$gid
export DOCKER_CONFIG="${DOCKER_CONFIG:-$HOME/.docker}"
export HOME="$tmp/operator"
mkdir -m 700 "$HOME"
export B9R_GIT_SSH_DIR="$HOME/.ssh" B9R_GIT_RELAY_STATE="$tmp/relay"
cleanup() {
    local status=$?
    if ((status != 0)); then
        "${compose[@]}" logs >&2 || :
        docker logs "$upstream" >&2 || :
    fi
    docker rm -f "$B9R_WORKSPACE_NAME" "$upstream" >/dev/null 2>&1 || :
    "${compose[@]}" down >&2 || :
    rm -rf -- "$tmp"
}
trap cleanup EXIT
mkdir -m 700 "$B9R_GIT_SSH_DIR" "$B9R_GIT_RELAY_STATE" "$tmp/upstream" "$tmp/client"
ssh-keygen -q -t ed25519 -N '' -f "$B9R_GIT_SSH_DIR/id_ed25519"
ssh-keygen -q -t ed25519 -N '' -f "$tmp/upstream/host_key"
install -m 644 "$B9R_GIT_SSH_DIR/id_ed25519.pub" "$tmp/upstream/workspace.pub"
printf '[%s]:7990 %s\n' "$upstream" "$(head -1 "$tmp/upstream/host_key.pub")" >"$B9R_GIT_SSH_DIR/known_hosts"
grep -v '^ForceCommand ' "$root/proxies/git-ssh/sshd_config" >"$tmp/upstream/sshd_config"

engine_prepare_proxy_network ''
"${compose[@]}" build
# Reuse the relay's OpenSSH installation and add Git only to the fixture.
docker tag b9r-git-ssh:local b9r-git-ssh-smoke-base:local
docker build -t "$fixture" - <<'DOCKERFILE'
FROM b9r-git-ssh-smoke-base:local
RUN apt-get update && apt-get install -y --no-install-recommends git && rm -rf /var/lib/apt/lists/*
DOCKERFILE
docker run -d --name "$upstream" --network b9r-internet-bridge \
    -e B9R_GIT_RELAY_UID -e B9R_GIT_RELAY_GID \
    -v "$tmp/upstream:/etc/b9r-relay:ro" "$fixture" /usr/sbin/sshd -D -e -p 7990 -f /etc/b9r-relay/sshd_config
engine_wait_for_command 30 "$upstream" bash -c ': </dev/tcp/127.0.0.1/7990'
docker exec --user "$uid:$gid" "$upstream" git init --bare --initial-branch=main /tmp/upstream.git
B9R_WORKSPACE_ID=$(docker run -d --name "$B9R_WORKSPACE_NAME" --network b9r-workspaces \
    --label dev.baibysitter.managed=true --label "dev.baibysitter.shell-user=b9r-relay:$uid:$gid" \
    -e B9R_GIT_RELAY_UID -e B9R_GIT_RELAY_GID \
    --workdir /workspace -v "$tmp/client:/workspace" "$fixture" /bin/sleep infinity)
engine_wait_for_command 30 "$B9R_WORKSPACE_ID" id b9r-relay
export B9R_WORKSPACE_ID
# Explicit disable is still available for unrelated tests and untrusted workspaces.
B9R_GIT_SSH_DIR=none "$root/hooks/workspace/post-up/20-git-ssh"
test -z "$(docker ps -a --filter 'name=^/b9r-git-ssh$' -q)"
# Default provisioning uses the operator SSH directory with no opt-in.
env -u B9R_GIT_SSH_DIR "$root/hooks/workspace/post-up/20-git-ssh"
test -z "$(docker port b9r-git-ssh)"
test "$(docker exec b9r-git-ssh id -u b9r-relay)" = "$uid"
test "$(docker exec b9r-git-ssh id -g b9r-relay)" = "$gid"
test "$(docker inspect --format '{{range .Mounts}}{{println .Destination .RW}}{{end}}' b9r-git-ssh | grep -cE '^(/home/b9r-relay/.ssh|/etc/b9r-relay) false$')" = 2
docker exec "$B9R_WORKSPACE_ID" test ! -e /home/b9r-relay/.ssh/id_ed25519
test "$(docker exec "$B9R_WORKSPACE_ID" stat -c '%u:%g:%a' /etc/b9r/git-ssh/key)" = "$uid:$gid:600"
client=(docker exec --user "$uid:$gid" --workdir /workspace "$B9R_WORKSPACE_ID")
url="ssh://b9r-relay@$upstream:7990/tmp/upstream.git"
"${client[@]}" bash -ec '
    git clone "$1" repo
    cd repo
    printf "git over the SSH relay\n" >README
    git add README
    git -c user.name=Fixture -c user.email=fixture@example.invalid commit -m initial
    git push origin HEAD:main
    git fetch origin main
    git clone "$1" ../second
    cmp README ../second/README
' bash "$url"

if "${client[@]}" git ls-remote "${url}.missing" >"$tmp/missing.out" 2>"$tmp/missing.err"; then
    echo 'Git unexpectedly accepted a missing repository' >&2
    exit 1
fi
grep -F 'does not appear to be a git repository' "$tmp/missing.err"

# The runtime-created relay account survives an ordinary container restart.
docker restart b9r-git-ssh >/dev/null
engine_wait_for_command 30 b9r-git-ssh bash -c ': </dev/tcp/127.0.0.1/22'
"${client[@]}" git ls-remote "$url" | grep -F 'refs/heads/main'

# Remove the upstream pin, not the workspace-to-relay pin.
cp "$B9R_GIT_SSH_DIR/known_hosts" "$tmp/known_hosts"
: >"$B9R_GIT_SSH_DIR/known_hosts"
if "${client[@]}" git ls-remote "$url" >"$tmp/unknown.out" 2>"$tmp/unknown.err"; then
    echo 'Git unexpectedly accepted an unknown upstream host key' >&2
    exit 1
fi
grep -F 'Host key verification failed' "$tmp/unknown.err"
cp "$tmp/known_hosts" "$B9R_GIT_SSH_DIR/known_hosts"
# Revocation is independent of the enable/disable setting. Exercise before removing
# the fixture solely to check that its old relay credential no longer works.
B9R_GIT_SSH_DIR=none "$root/hooks/workspace/post-down/20-git-ssh"
test ! -s "$B9R_GIT_RELAY_STATE/workspace.pub"
if "${client[@]}" git ls-remote "$url" >"$tmp/revoked.out" 2>"$tmp/revoked.err"; then
    echo 'Git unexpectedly accepted a revoked workspace key' >&2
    exit 1
fi
grep -F 'Permission denied' "$tmp/revoked.err"
echo 'Default hooks, clone, unrestricted push, fetch, alternate port, host-key enforcement and revocation passed.'
