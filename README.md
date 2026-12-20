# baibysitter

<img src="assets/baibysitter.svg" alt="baibysitter wordmark with green ai lettering and a safety gate icon" width="410">

**Childproof your infrastructure.**

*Don't let your AI put SSH keys in its mouth.*

baibysitter is a project for running untrusted AI coding agents in isolated development environments. The goal is to give an agent room to edit code and run tests while limiting which files, credentials, networks, and host resources it can reach.

## Project status

The Bash MVP creates Debian 13 workspaces with an inner Docker daemon on Docker + Sysbox. Docker can also run plain Debian workspaces with the `builtin` runtime. Podman support is experimental and uses `builtin`. It is intended for development and compatibility testing. Support for untrusted agents depends on the planned safeguards below.

## Planned safeguards

- **Isolated workspaces.** Run each agent session in a disposable environment. Expose a dedicated working copy and explicitly approved files so the agent can work without broad access to the host filesystem.
- **Network restrictions.** Deny outbound network access by default. Allow approved destinations for tasks that need network access, such as fetching dependencies, while keeping private networks and host services out of reach.
- **Credential protection.** Keep host SSH keys, SSH agent sockets, cloud credentials, and inherited secrets outside the workspace by default. For tasks that need authenticated access, the plan is to grant narrowly scoped, short-lived credentials explicitly.
- **Resource limits.** Bound CPU, memory, disk usage, process count, and session duration to limit how much a single run can consume.
- **Runtime adapters.** Use a common policy model across container and VM backends. Each adapter would declare which safeguards it can enforce. If the selected backend cannot enforce a required safeguard, the environment should refuse to start.

## The `b9r` CLI

On Windows, start with the [Debian on WSL quickstart](docs/wsl-quickstart.md).

Run the bootstrap as your regular user on Linux or WSL with Bash, curl, Git, GNU coreutils, and `flock` from util-linux. Install Git yourself first (on Debian/Ubuntu: `sudo apt install curl git`). The bootstrap never installs packages.

```bash
curl -fsSL https://raw.githubusercontent.com/praml-dev/baibysitter/main/install.sh | bash
"$HOME/.baibysitter/b9r" setup
```

The bootstrap only clones the full repository to `~/.baibysitter` and prints the setup command; rerunning it leaves an existing checkout unchanged. Run setup explicitly as your regular user. On Debian and Ubuntu, first setup shows an editable host plan: Docker + Sysbox is suggested; choose 1 to change the engine or 2 to change the runtime before approving. Setup does not change Docker's daemon-wide default runtime. Successful installed setup links `~/.local/bin/b9r` and configures PATH for Bash or Zsh; it also enables active workspace selection in Bash. Open a new login session afterwards for these changes and any Docker group change. Other shells need `~/.local/bin` on PATH manually. Setup from a development checkout never redirects the installed command. A declined or failed setup keeps the checkout for retry, but is not a successful host installation. See [host setup](docs/setup.md). Use `b9r update` explicitly to fast-forward the installed branch. Updates refuse local tracked edits or changes that would overwrite untracked files, including `config.sh`.

In a terminal, the installed `b9r` checks the current branch for updates in the background at most once per 24 hours, even if a check fails. If a fast-forward is available, a later command shows the latest commit subjects on stderr. Nothing is installed automatically; run `b9r update` when ready. Help, list, and explicit updates skip the check, as do commands whose stdin, stdout, or stderr is not a terminal. Set `B9R_NO_UPDATE_CHECK=1` to disable both checks and notices. State lives under `${XDG_CACHE_HOME:-$HOME/.cache}/baibysitter/update-notice`, outside the checkout.

The default backend is Docker + Sysbox. Setup loads saved defaults, asks for the engine and runtime, offers package maintenance on APT-based hosts, and runs an isolated workspace smoke test before saving local defaults. The daily dependency workflow can propose updates for Sysbox, CLIProxyAPI, and the socat forwarding image; see [automated dependency proposals](docs/dependency-updates.md). Your account needs access to the selected Docker daemon. See [host setup](docs/setup.md) for unattended operation, package sources, and the backend matrix. New Docker developer workspaces use a shared Baibysitter bridge with outbound Internet access. The MVP does not enforce an egress policy or add b9r CPU limits.

```bash
b9r diag
b9r create debian-13 as dev-001
b9r list
b9r use dev-001
b9r shell
b9r run -- uname -a
b9r run --name dev-001 -- docker run --rm debian:13 cat /etc/debian_version
b9r run help
b9r update help
b9r forward 8081:dev-001:8080
b9r forward 5353:dev-001:53/udp
b9r forward
b9r unforward 8081
b9r unforward 5353/udp
b9r rm
```

`b9r forward HOST:WORKSPACE:TARGET[/tcp|udp]` publishes an individual port on all IPv4 interfaces of the selected Docker host; TCP is the default. Forwarding is intended for local Docker, but the CLI does not reject remote daemons. Verify that Docker is targeting the intended local daemon before running `b9r forward` or `b9r unforward`. Example: `b9r forward 8081:dev-001:8080` or `b9r forward 5353:dev-001:53/udp`. Run `b9r forward` to list Docker-backed rules and relay state, and `b9r unforward HOST[/tcp|udp]` to remove one (TCP is the default). A rule requires its target workspace to be running. TCP and UDP can share a host port number. Forwarders use Docker bridge DNS, survive CLI exit under Docker's `unless-stopped` policy, and are removed with `b9r rm`; stale rules are shown as orphaned and prevent workspace-name reuse until removed. Forwarding does not authenticate or encrypt application traffic. The published bind is `0.0.0.0`, so host/network reachability depends on Docker and host networking; no firewall or WSL configuration is changed. The target service must listen on the workspace network interface, not only its loopback.

`b9r diag` reports the selected engine and runtime and tests Debian 13 startup, Docker-in-Docker, and a second nested Docker daemon. Checks use a temporary workspace. The nested checks run local images without external container networking and skip the `builtin` runtime. A failed check exits with status 1.

With the default backend, the outer container runs with Sysbox and has its own inner Docker daemon. The host Docker socket stays on the host. `b9r run` still defaults to the container user (root on the bundled images). New workspaces provision the creating Linux user's login, numeric UID and primary GID, with a writable home and a hostname matching a DNS-label workspace name (such as `test001`). `b9r shell` starts interactive Bash as that user in their home. Use `--as root` for maintenance or `--as USER` to enter an older workspace without changing it. Under `sudo` the account follows the invoking user; a direct root invocation uses the unprivileged `b9r` account instead. Workspace creation refuses UID, GID, or name collisions rather than changing existing accounts. The installer does not mount host directories or copy host credentials; runtime user-namespace mapping can still affect later bind mounts. Removing a workspace deletes its container and local changes.

Commands live in [`modules/`](modules/) and follow the [module contract](docs/modules.md). The MVP Dockerfile lives in `images/debian-13/`. A future `playpens/` directory will hold Dockerfiles and per-environment limit settings once their configuration format is agreed.

## License

[Apache License 2.0](LICENSE).
