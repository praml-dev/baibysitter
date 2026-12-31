#!/usr/bin/env bash
set -euo pipefail

source "$B9R_ROOT/lib/engines/$B9R_ENGINE.sh"

compose_file="$B9R_ROOT/proxies/git/compose.yaml"
project=b9r-proxy-git
service=git
action=${1-start}

fail() { printf 'b9r: %s\n' "$*" >&2; return 1; }

ssh_directory() {
    local dir=${B9R_GIT_SSH_DIR-} home=$HOME key header account
    [[ $dir != none ]] || return 0
    if [[ -z $dir ]]; then
        if (( EUID == 0 )) && [[ -n ${SUDO_UID-} ]]; then
            account=$(getent passwd "$SUDO_UID") || return
            IFS=: read -r _ _ _ _ _ home _ <<<"$account"
        fi
        dir="$home/.ssh"
        [[ -d $dir ]] || return 0
    fi
    dir=$(realpath -e -- "$dir") || return
    for key in "$dir"/*; do
        [[ -f $key && ! -L $key && -r $key ]] || continue
        IFS= read -r -n 128 header <"$key" || continue
        case ${header%$'\r'} in
            '-----BEGIN OPENSSH PRIVATE KEY-----'|'-----BEGIN RSA PRIVATE KEY-----'|\
            '-----BEGIN EC PRIVATE KEY-----'|'-----BEGIN DSA PRIVATE KEY-----'|\
            '-----BEGIN PRIVATE KEY-----'|'-----BEGIN ENCRYPTED PRIVATE KEY-----')
                printf '%s\n' "$dir"
                return ;;
        esac
    done
    [[ -z ${B9R_GIT_SSH_DIR-} ]] || fail 'B9R_GIT_SSH_DIR contains no supported private key files'
}

B9R_GIT_SSH_SOURCE=$(ssh_directory) || exit 1
[[ -n $B9R_GIT_SSH_SOURCE ]] || exit 0

# Only a local engine may bind-mount the operator's SSH directory.
if [[ -n ${DOCKER_CONTEXT-} || -z ${DOCKER_HOST-} ]]; then
    endpoint=$(docker context inspect --format '{{.Endpoints.docker.Host}}')
else
    endpoint=$DOCKER_HOST
fi
[[ $endpoint == unix:///* ]] || fail 'the Git proxy requires a local Docker socket for host SSH files'

exec {lock_fd}<"$B9R_ROOT/proxies/git"
flock -x "$lock_fd"
if record=$(engine_proxy_inspect '' "$project" 2>/dev/null); then
    read -r id state owner compose_project compose_service <<<"$record"
    [[ $id =~ ^[0-9a-f]{64}$ && $owner == git && $compose_project == "$project" && $compose_service == "$service" ]] ||
        fail "$project conflicts with the configured Git proxy"
    mounted=$(engine_proxy_call '' 10s container inspect --format \
        '{{range .Mounts}}{{if eq .Destination "/run/b9r-git/ssh"}}{{.Type}} {{.RW}} {{.Source}}{{end}}{{end}}' "$id")
    [[ $mounted == "bind false $B9R_GIT_SSH_SOURCE" ]] ||
        fail "$project is configured with a different SSH directory"
else
    names=$(engine_proxy_names '')
    if grep -Fxq -- "$project" <<<"$names"; then fail "unable to inspect $project"; fi
    if [[ $action == update ]]; then exit 0; fi
fi

engine_prepare_proxy_network ''
ids=$(stat -c '%u %g' -- "$B9R_GIT_SSH_SOURCE")
read -r B9R_GIT_UID B9R_GIT_GID <<<"$ids"
B9R_GIT_WORKSPACE_CIDR=$(engine_proxy_call '' 10s network inspect --format \
    '{{(index .IPAM.Config 0).Subnet}}' b9r-workspaces)
export B9R_GIT_UID B9R_GIT_GID B9R_GIT_WORKSPACE_CIDR B9R_GIT_SSH_SOURCE

case "$action" in
    start)
        status=0
        timeout --foreground --kill-after=2s 10s docker exec --user 0 "$B9R_WORKSPACE_ID" \
            test -x /usr/bin/b9r-git-proxy || status=$?
        if (( status == 1 )); then exit 0; fi
        (( status == 0 )) || exit "$status"
        engine_compose_up '' "$compose_file" "$project" "$service" 30
        timeout --foreground --kill-after=2s 10s docker exec --user 0 "$B9R_WORKSPACE_ID" \
            git config --system core.sshCommand '/usr/bin/b9r-git-proxy client'
        timeout --foreground --kill-after=2s 10s docker exec --user 0 "$B9R_WORKSPACE_ID" \
            git config --system ssh.variant ssh
        ;;
    update)
        bash "$B9R_ROOT/proxies/git/build.sh"
        engine_compose_project '' "$compose_file" "$project" 900s build --pull "$service"
        ;;
    *) fail 'invalid Git proxy action' ;;
esac
