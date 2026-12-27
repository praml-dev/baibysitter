#!/bin/sh
set -eu

cat /etc/skel/.config/b9r/bashrc >> /etc/skel/.bashrc
rm /etc/skel/.config/b9r/bashrc
chmod 600 /etc/skel/.pi/agent/auth.json
chmod 755 /usr/local/bin/b9r-dind
ln -s /run/b9r-dind/docker.sock /run/docker.sock

ln -s ../lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm
npm install -g --ignore-scripts --engine-strict --no-audit --no-fund \
    @earendil-works/pi-coding-agent @openai/codex
pi --version
codex --version
apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends claude-code
claude --version
apt-get clean
rm -rf /var/lib/apt/lists/*
# Install configured, unpinned Pi packages into the skeleton copied to new homes.
# Update extensions only; the CLI was already installed globally above.
PI_CODING_AGENT_DIR=/etc/skel/.pi/agent npm_config_ignore_scripts=true pi update --extensions
npm cache clean --force
