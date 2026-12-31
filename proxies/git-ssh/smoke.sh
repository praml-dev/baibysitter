#!/usr/bin/env bash
# Run only on a disposable Docker runner.
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
source "$root/lib/engines/docker.sh"
tmp=$(mktemp -d)
compose=(docker compose -p b9r-git-ssh-smoke -f "$root/proxies/git-ssh/compose.yaml")
upstream=b9r-git-upstream-fixture
fixture=b9r-git-ssh-fixture
uid=$(id -u)
gid=$(id -g)
export B9R_GIT_RELAY_UID=$uid B9R_GIT_RELAY_GID=$gid
export B9R_GIT_SSH_DIR="$tmp/host-ssh" B9R_GIT_RELAY_STATE="$tmp/relay"
cleanup() {
    local status=$?
    if ((status != 0)); then
        "${compose[@]}" logs >&2 || :
        docker logs "$upstream" >&2 || :
    fi
    "${compose[@]}" down >&2 || :
    docker rm -f "$upstream" >/dev/null 2>&1 || :
    rm -rf -- "$tmp"
}
trap cleanup EXIT
mkdir -m 700 "$B9R_GIT_SSH_DIR" "$B9R_GIT_RELAY_STATE" "$tmp/upstream" "$tmp/client"
mkdir -m 700 "$tmp/client/.ssh"
ssh-keygen -q -t ed25519 -N '' -f "$tmp/client/.ssh/id_ed25519"
ssh-keygen -q -t ed25519 -N '' -f "$B9R_GIT_RELAY_STATE/host_key"
ssh-keygen -q -t ed25519 -N '' -f "$B9R_GIT_SSH_DIR/id_ed25519"
ssh-keygen -q -t ed25519 -N '' -f "$tmp/upstream/host_key"
install -m 644 "$tmp/client/.ssh/id_ed25519.pub" "$B9R_GIT_RELAY_STATE/workspace.pub"
install -m 644 "$B9R_GIT_SSH_DIR/id_ed25519.pub" "$tmp/upstream/workspace.pub"
printf 'b9r-git-ssh %s\n' "$(head -1 "$B9R_GIT_RELAY_STATE/host_key.pub")" >"$tmp/client/.ssh/known_hosts"
printf '[%s]:2222 %s\n' "$upstream" "$(head -1 "$tmp/upstream/host_key.pub")" >"$B9R_GIT_SSH_DIR/known_hosts"
install -m 755 "$root/proxies/git-ssh/client" "$tmp/client/git-ssh"
grep -v '^ForceCommand ' "$root/proxies/git-ssh/sshd_config" >"$tmp/upstream/sshd_config"

engine_prepare_proxy_network ''
"${compose[@]}" up -d --build
# Reuse the relay's OpenSSH installation and add Git only to the fixture.
image=$("${compose[@]}" images -q b9r-git-ssh)
docker tag "$image" b9r-git-ssh-smoke-base:local
docker build -t "$fixture" - <<'DOCKERFILE'
FROM b9r-git-ssh-smoke-base:local
RUN apt-get update && apt-get install -y --no-install-recommends git && rm -rf /var/lib/apt/lists/*
DOCKERFILE
docker run -d --name "$upstream" --network b9r-internet-bridge \
    -v "$tmp/upstream:/etc/b9r-relay:ro" "$fixture" -p 2222 -f /etc/b9r-relay/sshd_config
docker exec --user "$uid:$gid" "$upstream" git init --bare --initial-branch=main /tmp/upstream.git

client=(docker run --rm --network b9r-workspaces --user "$uid:$gid" \
    --entrypoint /bin/bash --workdir /workspace \
    --env HOME=/home/b9r-relay --env GIT_SSH=/workspace/git-ssh --env GIT_SSH_VARIANT=ssh \
    -v "$tmp/client:/workspace" -v "$tmp/client/.ssh:/home/b9r-relay/.ssh:ro" "$fixture")
url="ssh://b9r-relay@$upstream:2222/tmp/upstream.git"
"${client[@]}" -ec '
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

# An upstream command failure must fail Git, not just close the stream.
if "${client[@]}" -ec 'git ls-remote "${1}.missing"' bash "$url" >"$tmp/missing.out" 2>"$tmp/missing.err"; then
    echo 'Git unexpectedly accepted a missing repository' >&2
    exit 1
fi
grep -F 'does not appear to be a git repository' "$tmp/missing.err"

# Remove the upstream pin, not the workspace-to-relay pin.
: >"$B9R_GIT_SSH_DIR/known_hosts"
if "${client[@]}" -ec 'git ls-remote "$1"' bash "$url" >"$tmp/unknown.out" 2>"$tmp/unknown.err"; then
    echo 'Git unexpectedly accepted an unknown upstream host key' >&2
    exit 1
fi
grep -F 'Host key verification failed' "$tmp/unknown.err"
echo 'Clone, push, fetch and strict upstream host-key checking passed.'
