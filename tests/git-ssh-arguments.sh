#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../proxies/git-ssh" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cat >"$tmp/ssh" <<'STUB'
#!/usr/bin/env bash
printf '%s\0' "$@"
STUB
chmod +x "$tmp/ssh"
export PATH="$tmp:$PATH"
command="git-receive-pack '/project/repo.git'"
mapfile -d '' -t args < <("$root/client" -o SendEnv=GIT_PROTOCOL -p 7990 git@bitbucket.example.com "$command")
[[ ${args[-1]} == $'7990\ngit@bitbucket.example.com\n'"$command" ]]
[[ ${args[-2]} == b9r-git-ssh ]]
mapfile -d '' -t outer < <(SSH_ORIGINAL_COMMAND="${args[-1]}" bash "$root/upstream")
[[ ${outer[-1]} == "$command" && ${outer[-2]} == git@bitbucket.example.com && ${outer[-4]} == 7990 ]]
for port in 0 65536; do
    if "$root/client" -p "$port" git@github.com "$command"; then exit 1; fi
    if SSH_ORIGINAL_COMMAND="$port"$'\ngit@github.com\n'"$command" bash "$root/upstream"; then exit 1; fi
done
if SSH_ORIGINAL_COMMAND='git@github.com' bash "$root/upstream"; then exit 1; fi
if "$root/client" -o ProxyCommand=evil git@github.com "$command"; then exit 1; fi
echo 'Client and relay preserve destination, nonstandard port and remote command; invalid ports and client options rejected.'
