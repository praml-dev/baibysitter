#!/bin/sh
# Floating workspace tools. b9r busts this layer's cache on each build.
set -eu
cd /opt/b9r-pi
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT

# Use the official managed installer in an isolated HOME, not in any user's
# Pi configuration. Download first so a truncated curl response cannot run.
curl -fsSL --retry 3 https://pi.dev/install.sh -o "$tmp/pi-install.sh"
mkdir "$tmp/home"
env -i HOME="$tmp/home" PATH=/usr/local/bin:/usr/bin:/bin TERM=dumb \
    PI_CODING_AGENT_DIR=/opt/b9r-pi/upstream npm_config_engine_strict=true \
    sh "$tmp/pi-install.sh" </dev/null
version=$(upstream/bin/pi --version)
release="/opt/b9r-pi/upstream/install/releases/$version"
test -x "$release/node_modules/.bin/pi"

# Install only the pinned extension releases; their Pi peers must come from
# the same official release as the launcher, never a second npm-installed Pi.
npm ci --omit=dev --legacy-peer-deps --ignore-scripts --no-audit --no-fund --engine-strict
ln -s "$release/node_modules/@earendil-works" node_modules/@earendil-works
ln -s "$release/node_modules/typebox" node_modules/typebox
npm cache clean --force
chmod -R a+rX upstream

# The skills homepage installer uses an HTTPS git remote. Ship the current
# public main archive instead, without a Git checkout or SSH credentials.
curl -fsSL --retry 3 'https://api.github.com/repos/praml-dev/skills/tarball/main' -o "$tmp/skills.tar.gz"
root=$(tar -tzf "$tmp/skills.tar.gz" | awk 'NR == 1 {sub(/\/$/, ""); print}')
case "$root" in praml-dev-skills-[0-9a-f]*) ;; *) echo 'Unexpected Praml Dev skills archive' >&2; exit 1 ;; esac
tar -xzf "$tmp/skills.tar.gz" --strip-components=1 -- "$root/skills" \
    "$root/LICENSE" "$root/THIRD_PARTY_NOTICES.md"
printf 'Workspace tooling: Pi %s; skills %s\n' "$version" "$root"

chmod 755 pi.mjs
ln -s /opt/b9r-pi/pi.mjs /usr/local/bin/pi
ln -s /opt/b9r-pi/upstream/bin/pi /usr/local/bin/pi-upstream
