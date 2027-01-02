#!/usr/bin/env bash
# The relay delegates ALL upstream SSH permissions until push filtering lands.
# Only use this increment with trusted workspaces.
set -euo pipefail

action=${1:?}
state=${B9R_GIT_RELAY_STATE:-${XDG_STATE_HOME:-$HOME/.local/state}/b9r-git-ssh}
compose_file="$B9R_ROOT/proxies/git-ssh/compose.yaml"
project=b9r-git-ssh
service=b9r-git-ssh

fail() { printf 'b9r Git SSH relay: %s\n' "$*" >&2; exit 1; }

# Revocation is independent of the current enable/disable setting.
if [[ $action == revoke ]]; then
    [[ -d $state/keys ]] || exit 0
else
    [[ ${B9R_GIT_SSH_DIR-} != none ]] || exit 0
    [[ $action != update || -d $state/keys ]] || exit 0
    B9R_GIT_RELAY_UID=$(id -u)
    B9R_GIT_RELAY_GID=$(id -g)
    (( B9R_GIT_RELAY_UID != 0 )) || fail 'run the relay as a non-root host operator (or disable with B9R_GIT_SSH_DIR=none)'
fi
[[ $state == /* ]] || fail 'state directory must be absolute'
[[ $action == update || ${B9R_WORKSPACE_NAME-} =~ ^[a-z0-9][a-z0-9-]*$ ]] || fail 'invalid workspace name'
umask 077
mkdir -p -- "$state/keys"
exec {lock_fd}>"$state/lock"
flock -x "$lock_fd"

refresh_keys() {
    local staged key
    staged=$(mktemp "$state/workspace.pub.XXXXXX")
    shopt -s nullglob
    for key in "$state"/keys/*.pub; do cat -- "$key" >>"$staged"; done
    chmod 644 "$staged"
    mv -fT -- "$staged" "$state/workspace.pub"
}

if [[ $action == revoke ]]; then
    rm -f -- "$state/keys/$B9R_WORKSPACE_NAME.pub"
    refresh_keys
    exit 0
fi

source "$B9R_ROOT/lib/engines/$B9R_ENGINE.sh"
socket=$(engine_standard_local_endpoint)
[[ -n $socket ]] || fail 'a local system Docker socket is required for host SSH files'
# A fresh operator may not have any SSH credentials yet.
if [[ -z ${B9R_GIT_SSH_DIR-} ]]; then
    B9R_GIT_SSH_DIR="$HOME/.ssh"
    [[ -d $B9R_GIT_SSH_DIR ]] || mkdir -m 700 -- "$B9R_GIT_SSH_DIR"
fi
B9R_GIT_SSH_DIR=$(realpath -e -- "$B9R_GIT_SSH_DIR") || fail 'SSH directory does not exist'
[[ -d $B9R_GIT_SSH_DIR ]] || fail 'SSH directory is not a directory'
B9R_GIT_RELAY_STATE=$(realpath -e -- "$state")
export B9R_GIT_SSH_DIR B9R_GIT_RELAY_STATE B9R_GIT_RELAY_UID B9R_GIT_RELAY_GID

if record=$(engine_proxy_inspect "$socket" "$project" 2>/dev/null); then
    read -r id status owner compose_project compose_service <<<"$record"
    [[ $id =~ ^[0-9a-f]{64}$ && $owner == git-ssh && $compose_project == "$project" && $compose_service == "$service" ]] ||
        fail 'existing relay is not the owned managed service'
    mounts=$(engine_proxy_call "$socket" 10s container inspect --format \
        '{{range .Mounts}}{{if or (eq .Destination "/home/b9r-relay/.ssh") (eq .Destination "/etc/b9r-relay")}}{{println .Destination .Type .RW .Source}}{{end}}{{end}}' "$id")
    grep -Fxq -- "/home/b9r-relay/.ssh bind false $B9R_GIT_SSH_DIR" <<<"$mounts" &&
        grep -Fxq -- "/etc/b9r-relay bind false $B9R_GIT_RELAY_STATE" <<<"$mounts" ||
        fail 'existing relay uses different SSH or state directories'
else
    names=$(engine_proxy_names "$socket")
    ! grep -Fxq -- "$project" <<<"$names" || fail 'cannot inspect existing relay'
    [[ $action != update ]] || exit 0
fi

if [[ $action == update ]]; then
    engine_compose_project "$socket" "$compose_file" "$project" 900s build --pull "$service"
    exit
fi
[[ $action == issue ]] || fail 'invalid action'
[[ ${B9R_WORKSPACE_ID-} =~ ^[0-9a-f]{64}$ ]] || fail 'invalid workspace ID'
account=$(engine_proxy_call "$socket" 10s container inspect --format '{{index .Config.Labels "dev.baibysitter.shell-user"}}' "$B9R_WORKSPACE_ID")
[[ $account =~ ^[a-zA-Z0-9_.-]+:([0-9]+):([0-9]+)$ ]] || fail 'workspace account is missing'
guest_uid=${BASH_REMATCH[1]} guest_gid=${BASH_REMATCH[2]}
# Full workspace recipes include these; minimal/custom images must supply them.
engine_proxy_call "$socket" 10s exec --user 0 "$B9R_WORKSPACE_ID" sh -ec 'command -v git >/dev/null && command -v ssh >/dev/null' ||
    fail 'workspace requires git and openssh-client'

[[ -f $state/host_key ]] || ssh-keygen -q -t ed25519 -N '' -f "$state/host_key"
refresh_keys
engine_prepare_proxy_network "$socket"
if ! engine_proxy_call "$socket" 10s image inspect b9r-git-ssh:local >/dev/null 2>&1; then
    engine_compose_project "$socket" "$compose_file" "$project" 900s build "$service"
fi
engine_compose_up "$socket" "$compose_file" "$project" "$service" 30
# Compose reports a running container before its entrypoint has started sshd.
engine_wait_for_command 30 "$service" bash -c ': </dev/tcp/127.0.0.1/22' ||
    fail 'relay SSH server did not become ready'

# Generate a distinct relay-only credential on the trusted host. Its private
# half is delivered only to the intended workspace account, never the upstream key.
tmp=$(mktemp -d "$state/key.XXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
ssh-keygen -q -t ed25519 -N '' -f "$tmp/key"
guest_exec() { engine_proxy_call "$socket" 10s exec --interactive --user 0 "$B9R_WORKSPACE_ID" "$@"; }
guest_exec install -d -m 755 /etc/b9r/git-ssh
guest_exec install -m 600 -o "$guest_uid" -g "$guest_gid" /dev/stdin /etc/b9r/git-ssh/key <"$tmp/key"
guest_exec install -m 755 /dev/stdin /usr/local/bin/b9r-git-ssh <"$B9R_ROOT/proxies/git-ssh/client"
printf 'b9r-git-ssh %s\n' "$(cat "$state/host_key.pub")" |
    guest_exec install -m 644 /dev/stdin /etc/b9r/git-ssh/known_hosts
guest_exec install -m 644 /dev/stdin /etc/b9r/git-ssh/config <<'CONFIG'
Host b9r-git-ssh
    HostName b9r-git-ssh
    User b9r-relay
    IdentityFile /etc/b9r/git-ssh/key
    IdentitiesOnly yes
    UserKnownHostsFile /etc/b9r/git-ssh/known_hosts
    GlobalKnownHostsFile /dev/null
CONFIG
install -m 644 "$tmp/key.pub" "$state/keys/$B9R_WORKSPACE_NAME.pub"
refresh_keys
guest_exec git config --system core.sshCommand /usr/local/bin/b9r-git-ssh
guest_exec git config --system ssh.variant ssh
printf 'b9r: Git SSH relay enabled for %s (trusted workspace; unrestricted upstream permissions).\n' "$B9R_WORKSPACE_NAME" >&2
