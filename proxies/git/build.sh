#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
source_dir="$root/proxies/git/src"
binary_dir="$root/images/default-rootfs/usr/bin"
binary="$binary_dir/b9r-git-proxy"
output=$(mktemp -- "$root/proxies/git/.build.XXXXXXXX")
trap 'rm -f -- "$output"' EXIT

(cd -- "$source_dir" && tar -cf - -- go.mod ./*.go) |
    docker run --rm -i --network none --env CGO_ENABLED=0 docker.io/library/golang:1.25-bookworm sh -eu -c '
        cd "$(mktemp -d)"
        tar -xf -
        go build -buildvcs=false -trimpath -o /tmp/b9r-git-proxy .
        cat /tmp/b9r-git-proxy
    ' >"$output"

test -s "$output"
if [[ ! -d $binary_dir ]]; then
    mkdir -p -- "$binary_dir"
    if (( EUID == 0 )); then chown --reference="${binary_dir%/*}" -- "$binary_dir"; fi
fi
if [[ -x $binary ]] && cmp -s -- "$output" "$binary"; then exit 0; fi
chmod 0755 "$output"
mv -fT -- "$output" "$binary"
