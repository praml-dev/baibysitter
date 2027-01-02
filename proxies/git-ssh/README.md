# Opt-in Git over SSH for Docker workspaces

The workspace reaches an OpenSSH relay on `b9r-workspaces`. The relay runs
OpenSSH against the Git remote over `b9r-internet-bridge`, using the host
operator's SSH directory mounted read-only. There is no published port, Git
command filter, or repository allowlist. Clone, fetch and push are governed
by the upstream server. A workspace authorized to use the relay can also
run remote SSH commands with those keys; authorize **only trusted
workspaces**. The operator's private keys are never copied into the workspace.

## Try it on a local Docker host

Use an existing b9r workspace (to create the two shared bridges) and run
the host commands from the Baibysitter checkout as the non-root operator,
against the **local** Docker daemon. Git and OpenSSH Client must be installed
inside the workspace (e.g. `sudo apt-get install git openssh-client`).

Create a separate login key **inside** the workspace. It authenticates to
the relay only. Then copy its public half to a host directory outside the
checkout; create a dedicated relay host key there as well:

```bash
ws=dev-001
workspace_user="$(id -un)" # Change if the workspace has a different login.
b9r run --name "$ws" --as "$workspace_user" -- bash -ec 'mkdir -p ~/.ssh; chmod 700 ~/.ssh; ssh-keygen -t ed25519 -N "" -f ~/.ssh/b9r-git-ssh'
export B9R_GIT_SSH_DIR="$HOME/.ssh"
export B9R_GIT_RELAY_STATE="$HOME/.local/state/b9r-git-ssh"
export B9R_GIT_RELAY_UID="$(id -u)" B9R_GIT_RELAY_GID="$(id -g)"
install -d -m 700 "$B9R_GIT_RELAY_STATE"
b9r run --name "$ws" --as "$workspace_user" -- bash -c 'cat ~/.ssh/b9r-git-ssh.pub' >"$B9R_GIT_RELAY_STATE/workspace.pub"
ssh-keygen -t ed25519 -N '' -f "$B9R_GIT_RELAY_STATE/host_key"
docker compose -p b9r-git-ssh -f proxies/git-ssh/compose.yaml up -d --build
```

Install the relay client and the **public** relay host-key pin. Add the SSH
profile to the workspace's `~/.ssh/config` once:

```bash
b9r run --name "$ws" --as "$workspace_user" -- bash -ec 'install -d ~/.local/bin; install -m 755 /dev/stdin ~/.local/bin/b9r-git-ssh' <proxies/git-ssh/client
printf 'b9r-git-ssh %s\n' "$(head -1 "$B9R_GIT_RELAY_STATE/host_key.pub")" |
  b9r run --name "$ws" --as "$workspace_user" -- bash -ec 'cat >>~/.ssh/known_hosts'
b9r run --name "$ws" --as "$workspace_user" -- bash -ec 'cat >>~/.ssh/config; chmod 600 ~/.ssh/config' <<'EOF'
Host b9r-git-ssh
    User b9r-relay
    IdentityFile ~/.ssh/b9r-git-ssh
    IdentitiesOnly yes
EOF
```

In the workspace, opt in per command (or set `core.sshCommand` and
`ssh.variant=ssh` locally in a repository):

```bash
GIT_SSH="$HOME/.local/bin/b9r-git-ssh" GIT_SSH_VARIANT=ssh git clone git@github.com:ORG/REPO.git
```

The relay uses standard OpenSSH identity filenames and the operator's
existing `known_hosts`. Add upstream host pins only after verifying them.
Host SSH config aliases, interactive passphrases, and SSH agents are not
used. No setup, update, build, or workspace lifecycle hook is changed.
Stop the relay with the same Compose command and environment, using `down`
in place of `up -d --build`.
