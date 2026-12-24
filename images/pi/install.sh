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

for extension in subagent@0.5.1 webfetch@0.3.8 websearch@0.2.7; do
    HOME="$tmp/home" upstream/bin/pi --agent-dir /opt/b9r-pi/upstream \
        install "npm:@pi-plugins/$extension"
done
ln -s "$release/node_modules" node_modules
chmod -R a+rX upstream

# The skills homepage installer uses an HTTPS git remote. Ship the current
# public main archive instead, without a Git checkout or SSH credentials.
curl -fsSL --retry 3 --retry-connrefused \
    https://codeload.github.com/praml-dev/skills/tar.gz/refs/heads/main -o "$tmp/skills.tar.gz"
tar -xzf "$tmp/skills.tar.gz" --strip-components=1 -- skills-main/skills \
    skills-main/LICENSE skills-main/THIRD_PARTY_NOTICES.md
digest=$(sha256sum "$tmp/skills.tar.gz")
printf 'Workspace tooling: Pi %s; skills main archive sha256:%s\n' "$version" "${digest%% *}"

chmod 755 pi.mjs
ln -s /opt/b9r-pi/pi.mjs /usr/local/bin/pi
ln -s /opt/b9r-pi/upstream/bin/pi /usr/local/bin/pi-upstream
