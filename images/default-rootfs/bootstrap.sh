#!/bin/sh
set -eu

cat /etc/skel/.config/b9r/bashrc >> /etc/skel/.bashrc
rm /etc/skel/.config/b9r/bashrc
chmod 600 /etc/skel/.pi/agent/auth.json
chmod 755 /usr/local/bin/b9r-dind
ln -s /run/b9r-dind/docker.sock /run/docker.sock
