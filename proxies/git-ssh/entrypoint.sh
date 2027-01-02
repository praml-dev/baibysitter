#!/bin/sh
set -eu

# The relay reads host keys as the same non-root UID/GID as their owner.
uid=${B9R_GIT_RELAY_UID:?missing relay UID}
gid=${B9R_GIT_RELAY_GID:?missing relay GID}
test "$uid" -ne 0
if ! id b9r-relay >/dev/null 2>&1; then
    groupadd -o -g "$gid" b9r-relay
    useradd -M -s /bin/sh -u "$uid" -g b9r-relay -p '*' b9r-relay
fi
test "$uid" = "$(id -u b9r-relay)"
test "$gid" = "$(id -g b9r-relay)"
mkdir -p /home/b9r-relay /run/sshd
chown "$uid:$gid" /home/b9r-relay
exec "$@"
