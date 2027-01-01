#!/usr/bin/env bash
set -euo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.."
# CI uses a fresh daemon so the test can exercise the real b9r network names.
[[ ${GITHUB_ACTIONS:-} == true && ${RUNNER_ENVIRONMENT:-} == github-hosted ]]
fixture=$(mktemp -d)
project=b9r-git-test
export B9R_ENGINE=docker B9R_RUNTIME=${B9R_TEST_RUNTIME:-runc}
export B9R_CREATE_ARGS='--provenance=false' B9R_NO_UPDATE_CHECK=1
export B9R_GIT_SSH_DIR="$fixture/ssh"
upstream_image="$project-upstream"
recipe=debian-13-minimal-git-ci
recipe_dir="images/$recipe"
mkdir -- "$recipe_dir"
cleanup() {
    docker logs b9r-proxy-git >&2 || true
    docker logs "$project-sshd" >&2 || true
    ./b9r rm --name "$project" >/dev/null 2>&1 || true
    ./b9r rm --name "$project-reuse" >/dev/null 2>&1 || true
    docker rm -f "$project-sshd" b9r-proxy-git >/dev/null 2>&1 || true
    docker image rm "$upstream_image" >/dev/null 2>&1 || true
    rm -rf -- "$fixture" "$recipe_dir"
}
trap cleanup EXIT

mkdir -p "$B9R_GIT_SSH_DIR" "$fixture/upstream"
chmod 700 "$B9R_GIT_SSH_DIR"
ssh-keygen -q -t ed25519 -N '' -f "$B9R_GIT_SSH_DIR/fixture-key"
ssh-keygen -q -t ed25519 -N '' -f "$fixture/upstream/host"
printf 'github.com,[code.example.test]:2222 %s\n' "$(cut -d' ' -f1-2 "$fixture/upstream/host.pub")" >"$B9R_GIT_SSH_DIR/known_hosts"
printf 'restrict,command="/fixture/upload-pack" %s\n' "$(cat "$B9R_GIT_SSH_DIR/fixture-key.pub")" >"$fixture/upstream/authorized_keys"
cat >"$fixture/upstream/upload-pack" <<'SH'
#!/bin/sh
set -eu
case "$SSH_ORIGINAL_COMMAND" in
    "git-upload-pack 'example/demo.git'"|"git-upload-pack '/different/repo.git'") ;;
    *) exit 1 ;;
esac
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

bash -c 'source lib/engines/docker.sh; engine_prepare_proxy_network'
mkdir "$fixture/build"
docker build -t "$upstream_image" -f - "$fixture/build" <<'DOCKER'
FROM debian:13-slim
RUN apt-get update \
    && apt-get install -y --no-install-recommends openssh-server git \
    && rm -rf /var/lib/apt/lists/* \
    && mkdir -p /run/sshd \
    && useradd -m -p "*" git
DOCKER
chmod 644 "$fixture/upstream/authorized_keys"
docker run -d --name "$project-sshd" --network b9r-internet-bridge --network-alias github.com \
    --network-alias code.example.test --network-alias unknown.example.test \
    --mount "type=bind,src=$fixture/upstream,dst=/fixture,readonly" "$upstream_image" \
    /usr/sbin/sshd -D -e -f /dev/null -h /fixture/host -p 22 -p 2222 \
    -o PasswordAuthentication=no -o StrictModes=no \
    -o AuthorizedKeysFile=/fixture/authorized_keys -o AllowUsers=git -o LogLevel=VERBOSE

# The stock minimal recipe must skip Git proxy setup, even with SSH keys
# configured and the proxy name occupied.
reserved=$(docker create --name b9r-proxy-git "$upstream_image" /bin/true)
./b9r create debian-13-minimal as "$project"
./b9r run --name "$project" -- test ! -x /usr/bin/b9r-git-proxy
test "$(docker inspect -f '{{.Id}}' b9r-proxy-git)" = "$reserved"
./b9r rm --name "$project"

# Exercise the proxy on the same workspace base without adding test
# dependencies to the stock catalog recipe.
bash proxies/git/build.sh
cp -- images/debian-13-minimal/Dockerfile "$recipe_dir/Dockerfile"
cat >>"$recipe_dir/Dockerfile" <<'DOCKER'

RUN apt-get update \
    && apt-get install -y --no-install-recommends git \
    && rm -rf /var/lib/apt/lists/*
COPY default-rootfs/usr/bin/b9r-git-proxy /usr/bin/b9r-git-proxy
DOCKER
if output=$(./b9r create "$recipe" as "$project" 2>&1); then exit 1; fi
printf '%s\n' "$output" | grep -F 'conflicts with the configured Git proxy'
test "$(docker inspect -f '{{.Id}}' b9r-proxy-git)" = "$reserved"
docker rm "$reserved"
./b9r rm --name "$project"

./b9r create "$recipe" as "$project"
proxy=$(docker inspect -f '{{.Id}}' b9r-proxy-git)
test -z "$(docker port "$proxy")"
test "$(docker inspect -f '{{index .Config.Labels "com.docker.compose.project"}}' "$proxy")" = b9r-proxy-git
workspace() { ./b9r run --name "$project" -- "$@"; }
workspace sh -ec '
    test -x /usr/bin/b9r-git-proxy
    test "$(git config --system core.sshCommand)" = "/usr/bin/b9r-git-proxy client"
    test ! -e /run/b9r-git/ssh/fixture-key
    test ! -e /run/b9r-git/ssh/known_hosts
    git clone git@github.com:example/demo.git /tmp/checkout
    test "$(cat /tmp/checkout/example)" = initial
'

printf 'updated\n' >"$fixture/source/example"
git -C "$fixture/source" commit -qam update
git -C "$fixture/source" push -q "$fixture/upstream/demo.git" main
workspace sh -ec '
    cd /tmp/checkout
    git fetch origin
    test "$(git show origin/main:example)" = updated
    git ls-remote ssh://git@code.example.test:2222/different/repo.git refs/heads/main
    if output=$(git ls-remote git@unknown.example.test:example/demo.git 2>&1); then exit 1; fi
    printf "%s\n" "$output" | grep -F "Host key verification failed"
    if output=$(git push origin HEAD:refs/heads/denied 2>&1); then exit 1; fi
    printf "%s\n" "$output" | grep -F "only git-upload-pack is supported"
'
workspace bash -ec '
    set -o pipefail
    exec 3<>/dev/tcp/b9r-proxy-git/9418
    printf "git-receive-pack example/demo\n" >&3
    timeout 5 cat <&3 | grep -aF "invalid Git proxy request" >/dev/null
'
test ! -e "$fixture/upstream/demo.git/refs/heads/denied"

docker stop "$proxy"
./b9r create "$recipe" as "$project-reuse"
test "$(docker inspect -f '{{.State.Health.Status}}' b9r-proxy-git)" = healthy
./b9r run --name "$project-reuse" -- git ls-remote git@github.com:example/demo.git refs/heads/main
printf '%s\n' 'PASS: b9r create, clone and fetch across Git hosts, denied unknown keys and writes, and shared proxy recovery.'
