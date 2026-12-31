#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
source_dir="$root/proxies/git/src"
binary="$root/images/default-rootfs/usr/bin/b9r-git-proxy"
stamp="$root/proxies/git/.build-id"
builder=docker.io/library/golang:1.25-bookworm

exec {lock_fd}<"$source_dir"
flock -x "$lock_fd"
platform=${DOCKER_DEFAULT_PLATFORM:-}
if [[ -z $platform ]]; then
    platform=$(docker version --format '{{.Server.Os}}/{{.Server.Arch}}')
fi
fingerprint=$(
    cd -- "$source_dir"
    { printf '%s\n' "$builder" "$platform"; sha256sum -- "$root/proxies/git/build.sh" go.mod ./*.go; } | sha256sum
)
if [[ -x $binary && -f $stamp && $(<"$stamp") == "$fingerprint" ]]; then exit 0; fi

mkdir -p -- "${binary%/*}"
stage=$(mktemp -d -- "$root/proxies/git/.build.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT

(cd -- "$source_dir" && tar -cf - -- go.mod ./*.go) |
    docker run --rm -i --network none --platform "$platform" --env CGO_ENABLED=0 "$builder" sh -eu -c '
        mkdir /tmp/b9r-git-src
        cd /tmp/b9r-git-src
        tar -xf -
        go build -buildvcs=false -trimpath -o /tmp/b9r-git-proxy .
        cat /tmp/b9r-git-proxy
    ' >"$stage/b9r-git-proxy"
test -s "$stage/b9r-git-proxy"
chmod 0755 "$stage/b9r-git-proxy"
mv -fT -- "$stage/b9r-git-proxy" "$binary"
printf '%s\n' "$fingerprint" >"$stage/build-id"
mv -fT -- "$stage/build-id" "$stamp"
