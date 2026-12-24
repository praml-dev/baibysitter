#!/bin/sh
# Register the resources downloaded by the Dockerfile.
set -eu
cd /opt/b9r-pi
export HOME=/tmp/b9r-pi-home

if [ -x pi-node/current/bin/node ]; then
    chmod -R a+rX pi-node
    for cmd in node npm npx; do
        ln -s "/opt/b9r-pi/pi-node/current/bin/$cmd" "/usr/local/bin/$cmd"
    done
fi
version=$(upstream/bin/pi --version)
node_version=$(node --version)
npm_version=$(npm --version)

extensions=$(node -p 'require("./settings.json").packages.join(" ")')
for extension in $extensions; do
    upstream/bin/pi --agent-dir /opt/b9r-pi/upstream install "$extension"
done
chmod -R a+rX upstream

# The skills homepage installer uses an HTTPS git remote. Ship the current
# public main archive instead, without a Git checkout or SSH credentials.
tar -xzf /tmp/b9r-skills.tar.gz --strip-components=1 -- skills-main/skills \
    skills-main/LICENSE skills-main/THIRD_PARTY_NOTICES.md
digest=$(sha256sum /tmp/b9r-skills.tar.gz)
printf 'Workspace tooling: Pi %s; skills main archive sha256:%s; Node %s; npm %s\n' \
    "$version" "${digest%% *}" "$node_version" "$npm_version"

chmod 755 pi.sh
ln -s /opt/b9r-pi/pi.sh /usr/local/bin/pi
ln -s /opt/b9r-pi/upstream/bin/pi /usr/local/bin/pi-upstream
