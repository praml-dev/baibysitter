#!/usr/bin/env bash
set -euo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
fixture=$(mktemp -d)
project="b9r-git-test-$$"
export B9R_GIT_WORKSPACE_NETWORK="$project-workspaces"
export B9R_GIT_EGRESS_NETWORK="$project-egress"
export B9R_GIT_CONFIG="$fixture/proxy"
export B9R_GIT_UID=$(id -u) B9R_GIT_GID=$(id -g)
workspace_image="$project-workspace"
upstream_image="$project-upstream"
cleanup() {
    docker compose -p "$project" logs >&2 || true
    docker logs "$project-sshd" >&2 || true
    docker compose -p "$project" down || true
    docker rm -f "$project-sshd" >/dev/null 2>&1 || true
    docker network rm "$B9R_GIT_WORKSPACE_NETWORK" "$B9R_GIT_EGRESS_NETWORK" >/dev/null 2>&1 || true
    docker image rm "$workspace_image" "$upstream_image" >/dev/null 2>&1 || true
    rm -rf -- "$fixture"
}
trap cleanup EXIT

mkdir "$fixture/proxy" "$fixture/upstream"
ssh-keygen -q -t ed25519 -N '' -f "$fixture/proxy/deploy"
ssh-keygen -q -t ed25519 -N '' -f "$fixture/upstream/host"
printf 'github.com %s\n' "$(cut -d' ' -f1-2 "$fixture/upstream/host.pub")" >"$fixture/proxy/known_hosts"
printf '{"example/demo":"/run/b9r-git/deploy"}\n' >"$fixture/proxy/allowlist.json"
printf 'restrict,command="/fixture/upload-pack" %s\n' "$(cat "$fixture/proxy/deploy.pub")" >"$fixture/upstream/authorized_keys"
cat >"$fixture/upstream/upload-pack" <<'SH'
#!/bin/sh
set -eu
[ "$SSH_ORIGINAL_COMMAND" = "git-upload-pack 'example/demo.git'" ]
exec git -c safe.directory=/fixture/demo.git upload-pack /fixture/demo.git
SH
chmod +x "$fixture/upstream/upload-pack"

git init -q --bare --initial-branch=main "$fixture/upstream/demo.git"
git init -q --initial-branch=main "$fixture/source"
git -C "$fixture/source" config user.name "Git proxy fixture"
git -C "$fixture/source" config user.email "fixture@example.invalid"
printf 'initial\n' >"$fixture/source/example"
git -C "$fixture/source" add example
git -C "$fixture/source" commit -qm initial
git -C "$fixture/source" push -q "$fixture/upstream/demo.git" main

docker network create --internal -o com.docker.network.bridge.gateway_mode_ipv4=isolated "$B9R_GIT_WORKSPACE_NETWORK"
docker network create "$B9R_GIT_EGRESS_NETWORK"
B9R_GIT_WORKSPACE_CIDR=$(docker network inspect -f '{{(index .IPAM.Config 0).Subnet}}' "$B9R_GIT_WORKSPACE_NETWORK")
export B9R_GIT_WORKSPACE_CIDR

docker build --target workspace -t "$workspace_image" .
docker build -t "$upstream_image" -f - . <<'DOCKER'
FROM debian:13-slim
RUN apt-get update \
    && apt-get install -y --no-install-recommends openssh-server git \
    && rm -rf /var/lib/apt/lists/* \
    && mkdir -p /run/sshd \
    && useradd -m -p "*" git
DOCKER
chmod 644 "$fixture/upstream/authorized_keys"
docker run -d --name "$project-sshd" --network "$B9R_GIT_EGRESS_NETWORK" --network-alias github.com \
    --mount "type=bind,src=$fixture/upstream,dst=/fixture,readonly" "$upstream_image" \
    /usr/sbin/sshd -D -e -f /dev/null -h /fixture/host \
    -o PasswordAuthentication=no -o StrictModes=no \
    -o AuthorizedKeysFile=/fixture/authorized_keys -o AllowUsers=git -o LogLevel=VERBOSE

docker compose -p "$project" up -d --build
workspace() {
    docker run --rm --network "$B9R_GIT_WORKSPACE_NETWORK" \
        --user "$B9R_GIT_UID:$B9R_GIT_GID" -e HOME=/work \
        --mount "type=bind,src=$fixture/worktree,dst=/work" "$workspace_image" "$@"
}
mkdir "$fixture/worktree"
workspace sh -ec '
    for attempt in 1 2 3 4 5; do
        if git ls-remote git@github.com:example/demo.git; then
            exec git clone git@github.com:example/demo.git checkout
        fi
        sleep 1
    done
    exit 1
'
test "$(cat "$fixture/worktree/checkout/example")" = initial

printf 'updated\n' >"$fixture/source/example"
git -C "$fixture/source" commit -qam update
git -C "$fixture/source" push -q "$fixture/upstream/demo.git" main
workspace sh -ec '
    cd checkout
    git fetch origin
    test "$(git show origin/main:example)" = updated
    if output=$(git ls-remote git@github.com:example/other.git 2>&1); then exit 1; fi
    printf "%s\n" "$output" | grep -F "repository is not allowed"
    if output=$(git push origin HEAD:refs/heads/denied 2>&1); then exit 1; fi
    printf "%s\n" "$output" | grep -F "only git-upload-pack is supported"
'
workspace bash -ec '
    set -o pipefail
    exec 3<>/dev/tcp/b9r-proxy-git/9418
    printf "git-receive-pack example/demo\n" >&3
    timeout 5 cat <&3 | grep -aF "repository is not allowed"
'
test ! -e "$fixture/upstream/demo.git/refs/heads/denied"
