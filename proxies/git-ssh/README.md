# Opt-in Git over SSH for trusted Docker workspaces

The workspace reaches OpenSSH on `b9r-workspaces`. The relay runs OpenSSH
against the requested upstream on `b9r-internet-bridge`, using the operator's
SSH directory read-only. There is no published port or Git command,
repository or branch filter in this increment. An authorized workspace can
use **all upstream SSH permissions** of the loaded keys, including remote
commands. **Do not enable it for untrusted agents.** The next increment
will add proxy-side Git filtering.

## Enable

Use a normal non-root operator on a local Docker host. Git and OpenSSH Client
are included in the standard Debian and Ubuntu workspace recipes; minimal
or custom images must supply them.

```bash
export B9R_GIT_SSH_DIR="$HOME/.ssh"
b9r create debian-13 as dev-001
b9r run --name dev-001 -- git clone git@github.com:ORG/REPO.git
```

The post-up hook starts/reconciles the shared Compose service and issues a
distinct relay-only key. It configures the workspace system Git settings
and pins the relay's public host key. The host's private Git keys are never
copied into the workspace. A nonstandard upstream SSH port works with the
ordinary URL syntax, for example
`ssh://git@bitbucket.example.com:7990/PROJECT/repo.git`.

Opt-in is per create/rebuild invocation: leave `B9R_GIT_SSH_DIR` unset (or
set it to `none`) for workspaces that should not receive a relay key.
Existing opted-in workspaces retain access until they are removed or
rebuilt. The post-down hook revokes the old key, even when the opt-in
variable is unset. The update hook builds an existing relay image when
opted in; it is reconciled at the next opted-in workspace creation.

The state directory defaults to `${XDG_STATE_HOME:-$HOME/.local/state}/b9r-git-ssh`.
Use the same state directory for create, rebuild and removal (an explicit
absolute `B9R_GIT_RELAY_STATE` may override it). It contains a dedicated
relay host key and the per-workspace public keys. There is no host port.

The relay uses standard OpenSSH identity filenames and the operator's
existing `known_hosts`, with strict verification on both SSH hops. Verify
upstream host keys before adding them. Host SSH config aliases, nonstandard
identity filenames, interactive passphrases and SSH agents are not supported
by this initial relay. The proxy container uses the operator's UID/GID.

To stop the shared relay, set `B9R_GIT_SSH_DIR` and `B9R_GIT_RELAY_STATE` to
the paths used at creation; export `B9R_GIT_RELAY_UID=$(id -u)` and
`B9R_GIT_RELAY_GID=$(id -g)`, then run:

```bash
docker compose -p b9r-git-ssh -f proxies/git-ssh/compose.yaml down
```

No filtering is enforced by baibysitter until the next increment.
