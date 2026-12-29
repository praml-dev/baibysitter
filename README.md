# baibysitter

<img src="assets/baibysitter.svg" alt="baibysitter wordmark with green ai lettering and a safety gate icon" width="410">

**Childproof your infrastructure.**

*Don't let your AI put SSH keys in its mouth.*

baibysitter is a project for running untrusted AI coding agents in isolated development environments. The goal is to give an agent room to edit code and run tests while limiting which files, credentials, networks, and host resources it can reach.

## Project status

Baibysitter is in pre-production development. Backward compatibility and migration paths for earlier versions, configurations, containers, and data are not currently guaranteed; changes may require a fresh setup or recreation of managed resources.

The Bash MVP defaults to Debian 13 and also provides an Ubuntu 24.04 LTS workspace image. Docker + Sysbox is the default backend; Docker can also use the `runc` runtime. Podman support is paused; Docker is the supported engine. The MVP is for development and compatibility testing, not for running untrusted agents.

## Milestones

| Milestone | Status | What it covers |
| --- | --- | --- |
| Easy installation | Done | A checkout-only bootstrap followed by explicit [`b9r setup`](docs/setup.md), with a [Debian on WSL quickstart](docs/wsl-quickstart.md). |
| Docker-in-Docker | Done | Docker + Sysbox starts a workspace-owned Docker daemon without mounting the host Docker socket. DinD is best effort on `runc`. |
| Bash and Zsh tab completion | Done | `b9r` completes command names and [supported arguments](docs/modules.md#shell-completion), including image IDs and workspace names. |
| Host → workspace port forwarding | Done | `b9r forward` publishes a workspace TCP port on the selected Docker host. It binds to all IPv4 interfaces. |
| Keep LLM provider credentials out of workspaces | In progress | On standard local Docker, [CLIProxyAPI keeps provider sign-ins in its own volume](docs/setup.md#workspace-inference-keys-on-standard-local-docker); eligible workspaces get their own revocable inference key. Fresh workspaces include static Pi proxy configuration; available models must be chosen separately. |
| Git proxy | Not started | Give workspaces controlled access to approved repositories without handing them forge credentials. |
| HTTP(S) proxy | Not started | Let workspaces reach approved web destinations, such as dependency registries, without opening general Internet access. |
| Workspace → host port forwarding | Not started | Add explicit forwarding rules for selected host services that a workspace needs to reach. |
| Workspace network isolation | In progress | Docker developer workspaces share an internal bridge with no direct external access. The LLM proxy has a separate route to its providers. An [offline-only worker prototype](https://github.com/praml-dev/baibysitter/pull/15) is separate and not merged. |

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

The bootstrap only clones the full repository to `~/.baibysitter` and prints the setup command; rerunning it leaves an existing checkout unchanged. Run setup explicitly as your regular user. On Debian and Ubuntu, first setup shows an editable host plan: Docker + Sysbox is suggested; choose 1 to change the runtime before approving. Setup does not change Docker's daemon-wide default runtime. Successful installed setup links `~/.local/bin/b9r` and configures PATH for Bash or Zsh; it also enables active workspace selection and command completion in Bash and, when available, Zsh, regardless of the login shell. Open a new login session afterwards for these changes and any Docker group change. Other shells need `~/.local/bin` on PATH manually. Setup from a development checkout never redirects the installed command. A declined or failed setup keeps the checkout for retry, but is not a successful host installation. See [host setup](docs/setup.md). Updates refuse local tracked edits or changes that would overwrite untracked files, including `config.sh`.

Run [`b9r update`](docs/modules.md#updating) to fast-forward the installed branch and run its update hooks. This updates an existing eligible LLM proxy and managed forwarding relays, but does not replace workspaces. If eligible workspaces exist, it prints a `b9r rebuild NAME...` command. Run it with the workspaces you want to replace; it asks once for the selection. **Rebuilding a workspace deletes its local data and interrupts forwarding connections.** Forwarding services stay in place and resolve the recreated workspace by name on the shared Docker network.

In a terminal, the installed `b9r` checks the current branch for updates in the background at most once per 24 hours, even if a check fails. If a fast-forward is available, a later command shows the latest commit subjects on stderr. Nothing is installed automatically; run `b9r update` when ready. Help, list, and explicit updates skip the check, as do commands whose stdin, stdout, or stderr is not a terminal. Set `B9R_NO_UPDATE_CHECK=1` to disable both checks and notices. State lives under `${XDG_CACHE_HOME:-$HOME/.cache}/baibysitter/update-notice`, outside the checkout.

The default backend is Docker + Sysbox. Setup loads saved defaults, asks for the engine and runtime, offers package maintenance on APT-based hosts, and runs an isolated workspace smoke test before saving local defaults. The daily dependency workflow can propose updates for Sysbox, CLIProxyAPI, and the socat forwarding image; see [automated dependency proposals](docs/dependency-updates.md). Your account needs access to the selected Docker daemon. See [host setup](docs/setup.md) for unattended operation, package sources, and the backend matrix. The [optional LLM proxy](docs/setup.md#optional-llm-proxy) is set up separately with `b9r llm-proxy setup`. Docker developer workspaces use a shared internal bridge. See the [network layout](docs/setup.md#docker-network-layout) for LLM access and loading images into the inner Docker daemon.

```bash
b9r diag
b9r create debian-13 as dev-001
b9r list
b9r shell
b9r run -- uname -a
docker pull debian:13
docker image save debian:13 | b9r run -- docker load
b9r run -- docker run --rm --pull=never debian:13 cat /etc/debian_version
b9r forward 8082:8081
b9r forward
b9r unforward 8082
b9r rm
```

In interactive Bash or Zsh, type `b9r ` (with a trailing space) and press Tab to see the available commands. Type a prefix, such as `b9r llm`, and press Tab to complete it. Command names and static arguments, such as `b9r create` image IDs, complete without Docker; workspace-name suggestions need a reachable engine. To reload shell integration after an update, open a new shell session or source `lib/b9r.bash` (Bash) or `lib/b9r.zsh` (Zsh) from your installed checkout. If your installation doesn't yet load the integration at startup, rerun interactive setup.

With the Bash or Zsh integration, a successful `b9r create` or `b9r use NAME` exports `B9R_CURRENT_NAME` for the current shell. Commands without an explicit workspace use this active name. Explicit targets do not change it; scripts can keep using `--name NAME` (or export `B9R_CURRENT_NAME` themselves). `b9r rm` without `--name` requires confirmation on a terminal and clears the active name after successful removal. Explicit `b9r rm --name NAME` keeps its script behavior.

**Forwarding is TCP-only.** `b9r forward HOST:WORKSPACE:TARGET` uses an explicit workspace. With an active workspace, `b9r forward 8080` maps port 8080 to port 8080, and `b9r forward 8082:8081` maps host port 8082 to workspace port 8081. List rules with `b9r forward` and remove one with `b9r unforward HOST`. Protocol suffixes are no longer accepted; remove existing UDP rules using the old CLI before updating.

Forwarding publishes on `0.0.0.0` of the selected Docker host without authentication or encryption. Verify Docker targets the intended daemon; the CLI does not reject remote hosts. The target workspace must be running, and its service must listen on the workspace network interface, not just loopback. Relays use Docker bridge DNS and Docker's `unless-stopped` policy. Removing a workspace removes its relays; orphaned relays block name reuse until removed. Baibysitter does not change firewall or WSL settings.

`b9r diag` reports the selected engine and runtime and checks basic workspace startup separately from inner Docker readiness. If the workspace's Docker daemon is ready, diag loads a small pinned BusyBox image from the host and runs a container without external container networking. If DinD is unavailable on `runc`, diag reports that and skips the container check. A failed check exits with status 1.

With the default backend, the outer container runs with Sysbox and has its own inner Docker daemon. The host Docker socket stays on the host. `b9r run` still defaults to the container user (root on the bundled images). New workspaces provision the creating Linux user's login, numeric UID and primary GID, with a writable home and a hostname matching a DNS-label workspace name (such as `test001`). `b9r shell` starts interactive Bash as that user in their home. Bundled Debian and Ubuntu images include `sudo`, and newly provisioned users belong to the passwordless `sudo` group, so privileged commands can be run with `sudo` (for example, `sudo apt update`). This only grants privilege; it does not enable container networking, so network-dependent APT commands still require connectivity. Use `--as root` for maintenance or `--as USER` to enter an older workspace without changing it. Under `sudo` the account follows the invoking user; a direct root invocation uses the unprivileged `b9r` account instead. Workspace creation refuses UID, GID, or name collisions rather than changing existing accounts. The installer does not mount host directories or copy host credentials; runtime user-namespace mapping can still affect later bind mounts. Removing a workspace deletes its container and local changes.

Use `B9R_CREATE_ARGS=--no-cache b9r create debian-13 as dev-001` to build the workspace image without reusing cached layers.

Workspaces are managed as separate Docker Compose projects. Creating the same workspace name again replaces its container and local files.

Fresh Debian and Ubuntu workspaces include the stock Pi CLI with settings for the `subagent`, `web_fetch`, and `web_search` extensions and CodeMode. The extensions are installed into the new-user skeleton during image build. Run `b9r shell` and then `pi`; see [the Pi quickstart](docs/wsl-quickstart.md#try-pi-in-a-workspace). Codex is installed with a static configuration for the workspace inference key and proxy; Claude Code is also installed and uses that key and proxy from interactive Bash. Choose models available through the proxy.

Commands live in [`modules/`](modules/) and follow the [module contract](docs/modules.md). Workspace images live in `images/<id>/`; Debian 13 remains the default. Ubuntu 24.04 removes the base image's pre-existing `ubuntu` UID/GID 1000 account and home so Baibysitter can safely provision the invoking user's identity. A future `playpens/` directory will hold Dockerfiles and per-environment limit settings once their configuration format is agreed.

## Uninstall manually

These steps remove the user-local `b9r` installation. They do **not** stop or remove workspaces, forwarding relays, images, networks, or the optional LLM proxy and its data volume. Published ports remain active if their containers are running. If you also want to remove workspaces or forwarding rules, back up any data you need and use `b9r rm --name NAME` or `b9r unforward HOST_PORT` for the specific resources **before** removing the CLI. `b9r rm` deletes the workspace's local data. Leave Docker, Sysbox, and other shared host packages alone.

1. Back up `~/.baibysitter/config.sh`, any local update hooks, and other local changes you want to keep. Make sure no `b9r` setup or update is running.
2. Check `readlink "$HOME/.local/bin/b9r"`. If it points to `$HOME/.baibysitter/b9r`, remove just that link with `rm -- "$HOME/.local/bin/b9r"`.
3. Remove the generated `# baibysitter active workspace` block from `~/.bashrc` and the `# baibysitter zsh integration` block from `${ZDOTDIR:-$HOME}/.zshrc`, if present. Remove the `# baibysitter PATH` block only if no other tools rely on it to find `~/.local/bin`.
4. Move `~/.baibysitter` to an unused backup path, such as `~/.baibysitter.backup`, or delete it once you no longer need its contents. Optionally remove `~/.b9r-install.lock` and `${XDG_CACHE_HOME:-$HOME/.cache}/baibysitter/update-notice`.
5. Open a new shell to clear the loaded `b9r` function and completion. To reinstall, follow the [installation instructions](#the-b9r-cli) above, including interactive `setup` to restore the shell integration.

## License

[Apache License 2.0](LICENSE).
