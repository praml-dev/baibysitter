# Go Git proxy proof of concept

The proxy gives Docker workspaces on `b9r-workspaces` read access to a shared
allowlist of GitHub repositories. Workspaces use regular
`git@github.com:owner/repo.git` remotes, and the proxy uses OpenSSH with keys
mounted only into the proxy container. The listener binds to the workspace
interface. The separate `b9r-internet-bridge` provides the proxy's default route.

## Run with existing b9r Docker networks

This uses Docker Compose with support for `gw_priority` and the networks created by Baibysitter.
Run the commands from this directory. Create a private directory outside the
repository with a read-only GitHub deploy key and a `known_hosts` file with
GitHub's verified SSH host key. Restrict key file permissions to the owner.

Export the configuration path, numeric IDs of the key's owner and the subnet of the workspace bridge:

```sh
export B9R_GIT_CONFIG=/absolute/path/to/git-proxy-config
export B9R_GIT_UID=$(id -u) B9R_GIT_GID=$(id -g)
B9R_GIT_WORKSPACE_CIDR=$(docker network inspect -f '{{(index .IPAM.Config 0).Subnet}}' b9r-workspaces)
export B9R_GIT_WORKSPACE_CIDR
```

Add an `allowlist.json` in that directory. Values are paths inside the proxy's
read-only mount. For private repositories, use one deploy key per repository.

```json
{
  "owner/repo": "/run/b9r-git/repo-key"
}
```

```sh
docker compose up -d --build
docker build --target workspace -t b9r-git-workspace:poc .
docker run --rm --network b9r-workspaces b9r-git-workspace:poc \
  git clone git@github.com:owner/repo.git
```

The example workspace image includes Git and configures the bundled client.
To use the client in a b9r workspace image, copy
`/usr/local/bin/b9r-git-proxy` from the built proxy image of the same
architecture. Set `core.sshCommand` to `/usr/local/bin/b9r-git-proxy client`
and `ssh.variant` to `simple` for the workspace. The PoC does not change b9r
workspace creation or setup. Its global Git SSH configuration in the example
workspace routes SSH-format Git operations through the proxy.

Each connection has a five-minute deadline. Clone, fetch and ls-remote are
supported for the GitHub scp-style SSH URL shown above. The server exposes
only Git's read-side `git-upload-pack` command, and every workspace on the
bridge has the same access. Each side needed for Git speaks the ordinary Git
pack protocol. The internal TCP protocol uses a length-bounded repository
line followed by raw input, then framed Git output, diagnostics and exit code
in the reverse direction.

## Verify

`bash integration.sh` builds both targets and uses disposable networks and
a real OpenSSH server with test keys. It tests clone, fetch and the rejection
of a denied repository and push. Run live Docker checks in CI or on an
approved disposable host. The fixture also tests a direct TCP request for a
write operation so the server-side restriction is exercised independently of
the Git wrapper.
