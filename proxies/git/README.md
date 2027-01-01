# Git proxy for Docker workspaces

Docker workspaces on `b9r-workspaces` can clone and fetch through
`b9r-proxy-git` with the usual Git SSH URLs. The service connects upstream
through `b9r-internet-bridge`, with no host port publication. It accepts any
Git SSH host and checks its host key before authenticating. Push is disabled.

## Use it

`b9r create` automatically starts or reuses the service when the local b9r
user has OpenSSH or PEM private key files in `~/.ssh`. The service mounts this
directory read-only. The full Debian and Ubuntu workspace images include the
Go client. Images without it, including stock `debian-13-minimal`, skip proxy
setup. The post-up hook configures Git to invoke the client when the proxy is
configured. Under
`sudo`, b9r uses the invoking user's home.

```sh
b9r create debian-13 as demo
b9r run --name demo -- git clone git@github.com:owner/repo.git
```

OpenSSH uses the mounted `known_hosts` and `known_hosts2` and rejects unknown
or changed host keys. Verify and add a host key on the b9r host before using
a new server. Use the actual hostname, SSH username and port in the URL.
The service reads regular private key files in that directory, including
keys with custom filenames. SSH aliases, per-host identity rules from `ssh/config`,
SSH agents and interactive key passphrases are outside this increment.

**All Docker workspaces on the shared bridge can read any repository the
loaded host keys authorize on a trusted SSH server.** Set
`B9R_GIT_SSH_DIR=/absolute/path/to/ssh-directory` in the environment if you want to supply a dedicated set of SSH keys and known
hosts. To skip starting the service during workspace creation, set
`B9R_GIT_SSH_DIR=none`. To stop access for existing workspaces on the shared
bridge, stop the `b9r-proxy-git` container as well.

Existing workspaces pick up the client on `b9r rebuild NAME`. `b9r update`
builds the image for an existing managed Compose service. The next workspace
creation reconciles the service with that image. If you change the SSH
directory, remove the managed `b9r-proxy-git` container before creating or
rebuilding a workspace. Replacing the service interrupts active Git connections.

## Build

`bash proxies/git/build.sh` compiles the Go sources in `proxies/git/src` by
running the Go container explicitly. It writes the resulting Linux binary to
`images/default-rootfs/usr/bin/b9r-git-proxy`. The workspace and proxy images
both consume that file. Interactive `b9r setup` builds it before probing the
first workspace, and `b9r update` rebuilds it after updating the checkout.
The build runs independently of SSH keys or an existing proxy container.
Run the script first when building the Dockerfiles directly. Git ignores
the generated binary.

## Verify

`integration.sh` runs in GitHub Actions on a fresh Docker daemon. It checks
that stock `debian-13-minimal` skips proxy setup, then adds Git and the client
only to a disposable recipe derived from that image. A separate OpenSSH
container with disposable keys verifies multiple Git hostnames, clone,
fetch, strict host key verification, read-only operation and shared proxy
reconciliation.
