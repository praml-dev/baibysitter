#!/bin/sh
# Pinned runtime layer, independent of the floating Pi and skills layer.
set -eu
cd /opt/b9r-pi
node_version=22.24.0
case "$(dpkg --print-architecture)" in
    amd64) arch=x64; sum=d97f6cf3dcda8aac8401ffc168b0e6b6debb387a10816752e40e4bc88de33fa2 ;;
    arm64) arch=arm64; sum=2c80687029b236cb3db838be270e061391b6cee0bf32ac9aa303a3f15c405152 ;;
    armhf) arch=armv7l; sum=94948a384274ed827f2c4cdb0e1c0a903fea0dd115d3b26b7118d40df06c6eb7 ;;
    ppc64el) arch=ppc64le; sum=3203ee4dab9ec56bdc61b322156af7b97e0c786eff2585485fdf6fb80d6f3d6c ;;
    s390x) arch=s390x; sum=d0e001d6aed2ffddf3b148082732b30426d47e8f1f93bf39403e602545289245 ;;
    *) echo 'b9r: no pinned Node release for this image architecture' >&2; exit 1 ;;
esac
archive=node-v$node_version-linux-$arch.tar.xz
curl -fsSL --retry 3 "https://nodejs.org/dist/v$node_version/$archive" -o "$archive"
printf '%s  %s\n' "$sum" "$archive" | sha256sum -c -
tar -xJf "$archive" -C /usr/local --strip-components=1
rm "$archive"
test "$(node --version)" = "v$node_version"
test "$(npm --version)" = 10.9.9
