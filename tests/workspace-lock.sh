#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
scratch=$(mktemp -d)
# Isolate the fixture from the real Git SSH relay and its grants.
export B9R_GIT_SSH_DIR=none B9R_GIT_RELAY_STATE="$scratch/git-ssh"
trap 'rm -rf -- "$scratch"' EXIT
trap 'printf "Workspace lock fixture failed on line %s\n" "$LINENO" >&2; tail -n 25 "$scratch/out" "$scratch/err" "$scratch/docker-calls" >&2' ERR
mkdir -p "$scratch/checkout" "$scratch/home" "$scratch/bin"
cp -a "$root/"{b9r,lib,modules,proxies,images,hooks} "$scratch/checkout/"
export HOME="$scratch/home" PATH="$scratch/bin:$PATH" B9R_ROOT="$scratch/checkout" B9R_ENGINE=docker B9R_RUNTIME=runc B9R_NO_UPDATE_CHECK=1
export DOCKER_CALLS="$scratch/docker-calls"
: >"$scratch/out"; : >"$scratch/err"; : >"$DOCKER_CALLS"
unset DOCKER_HOST DOCKER_CONTEXT
cat >"$scratch/bin/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$DOCKER_CALLS"
if [[ $1 == context && $2 == inspect ]]; then
    printf 'unix:///var/run/docker.sock\n'
    exit 0
fi
exit 73
STUB
chmod +x "$scratch/bin/docker"
cli="$scratch/checkout/b9r"

# A lock holder must remain visible after Git replaces workspace.sh.
git -C "$scratch/checkout" init -q --initial-branch=before
git -C "$scratch/checkout" config user.name 'b9r CI'
git -C "$scratch/checkout" config user.email ci@example.invalid
git -C "$scratch/checkout" config commit.gpgsign false
git -C "$scratch/checkout" add lib/workspace.sh
git -C "$scratch/checkout" commit -qm before
git -C "$scratch/checkout" switch -qc after
printf '\n# updated workspace implementation\n' >>"$scratch/checkout/lib/workspace.sh"
git -C "$scratch/checkout" commit -qam after
git -C "$scratch/checkout" switch -q before
exec 8<"$scratch/checkout/lib/workspace.sh"
exec 9<"$scratch/checkout/lib"
flock -x 9
git -C "$scratch/checkout" switch -q after
[[ ! /proc/$$/fd/8 -ef $scratch/checkout/lib/workspace.sh ]]
exec 8<&-

blocked() {
    local status=0
    : >"$DOCKER_CALLS"
    timeout --kill-after=1s 1s "$@" >"$scratch/out" 2>"$scratch/err" || status=$?
    if [[ $status != 124 ]]; then
        printf 'Expected the held workspace lock to block %q, got %s\n' "$*" "$status" >&2
        return 1
    fi
}
blocked "$cli" create debian-13 as test-lock
blocked "$cli" rm --name test-lock
blocked "$cli" forward 8080:test-lock:8081
blocked "$cli" unforward 8080
blocked "$cli" llm-proxy setup
blocked bash "$scratch/checkout/proxies/cliproxyapi/proxy.sh" update docker
flock -u 9
exec 9<&-

# Once released, each reaches the deliberately failing mock engine instead of hanging.
released() {
    local status=0
    : >"$DOCKER_CALLS"
    timeout --kill-after=1s 4s "$@" >"$scratch/out" 2>"$scratch/err" || status=$?
    if [[ $status == 124 || $status == 137 ]] || ! grep -qv '^context inspect ' "$DOCKER_CALLS"; then
        printf 'Expected %q to reach a post-lock engine operation after unlocking, got %s\n' "$*" "$status" >&2
        return 1
    fi
}
released "$cli" create debian-13 as test-lock
released "$cli" rm --name test-lock
released "$cli" forward 8080:test-lock:8081
released "$cli" unforward 8080
released "$cli" llm-proxy setup
released bash "$scratch/checkout/proxies/cliproxyapi/proxy.sh" update docker
printf 'Workspace, forwarding and proxy operations share the stable checkout lock.\n'
