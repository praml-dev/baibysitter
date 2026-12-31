# Host setup

### New Baibysitter installation on Debian or Ubuntu

Install the bootstrap prerequisites with `sudo apt update && sudo apt install -y curl git`. Run the streamed bootstrap as your regular user. It only creates a full checkout at `~/.baibysitter` and prints the next command; it never installs packages, runs setup, updates an existing checkout, or changes your command link or PATH. Missing Git is an error, not an offer to install it. The bootstrap assumes the standard Debian/Ubuntu system utilities are available. APT and sudo access must already be available to install host packages as a regular user. jq is not a prerequisite.

Then run setup explicitly from a terminal:

```bash
"$HOME/.baibysitter/b9r" setup
```

On Debian/Ubuntu, setup without a saved `config.sh` shows the first-host plan: APT packages, any official sources and their signing keys, service changes, checkout, command/PATH changes, and Docker group access if needed. That group grants root-level host access.

The plan includes missing packages from the common host package list (`git`, `curl`, `ca-certificates`, `gnupg`, `login`, `passwd`, and `python3-yaml`) regardless of which services are configured. Setup installs them together after approval, using APT to resolve dependencies without requesting upgrades of already installed packages. Standard Debian/Ubuntu system utilities are assumed to be available, and subsequent commands can rely on the installed host packages.

Use **1** to change the runtime. `sysbox` is recommended for running Docker inside a workspace. `runsc` is gVisor; nested Docker is experimental. `runc` is the standard Docker runtime; nested Docker is best effort. Podman support is paused.

Setup recalculates the plan after each choice. Answer `y` or `yes` once to approve the displayed sources and keys if missing, the listed packages at validated candidate versions, and any listed runtime registration and service reload. Setup refreshes APT metadata as needed and prints the resolved versions before installing without another package prompt. `n`, Enter at the main menu, EOF, or no controlling terminal leaves the host unchanged. Sudo can still ask for your password.

Setup reuses an accessible local Docker daemon without upgrading the engine. For package-managed Docker, the plan includes a missing Buildx plugin or a necessary Compose install or update. On a fresh host, it installs Docker Engine, CLI, containerd, Buildx and Compose together from Docker’s official signed APT repository. It leaves compatible plugins and externally managed installs alone. It refuses ambiguous or obsolete official candidates and uses APT’s no-removal option. Setup never changes Docker's daemon-wide default runtime. An already registered gVisor managed outside APT is reused without package changes.

Baibysitter offers to install Sysbox even if Docker has running or stopped containers. The vendor package may add network settings and restart Docker, interrupting workloads. If it needs a restart and finds containers, it can refuse installation or skip the restart. Baibysitter does not stop or remove existing containers to make the install succeed. A `sysbox-runc` executable on disk is not proof Docker can use it: check `docker info --format '{{json .Runtimes}}'`. If `sysbox-runc` is absent, repair Sysbox on the Docker host or rerun setup and choose `runc` if you do not need nested Docker.

On abort or failure, the checkout and any already completed approved steps remain. Review the error and rerun `"$HOME/.baibysitter/b9r" setup`. If Docker group enrollment happened, first sign out and back in (on WSL, type `exit` and reopen the distro as your regular user), then run `docker info` to check access.

Successful setup links `~/.local/bin/b9r` and adds shell integration to `~/.bashrc` and, when available, `${ZDOTDIR:-$HOME}/.zshrc`. Bash and Zsh get PATH wiring if needed; other shells need `~/.local/bin` added to PATH manually. Open a new terminal to load shell integration, or sign out and back in if group membership changed. Then run `b9r help`. Setup from a development checkout never redirects the installed link or edits shell PATH.

### Other hosts, backends, and existing checkouts

The bootstrap has the same checkout-only behavior on every host and on retries. Use `b9r update` explicitly for updates. On other hosts or checkouts with saved configuration, interactive setup checks and offers to install missing common host packages before its existing per-component maintenance prompts. Setup checks access after engine installation. For the standard local Docker socket, it offers to add your account to the `docker` group when needed. This grants root-level access and requires an explicit yes. Setup uses the group for its own smoke test after checking it with `sg`. Run `newgrp docker` or sign out and back in to enable Docker in your existing shell. `b9r setup --check` only verifies access and never changes group membership. [Docker's post-install guide](https://docs.docker.com/engine/install/linux-postinstall/)

```bash
b9r setup
b9r setup --status
b9r setup --component docker
b9r setup --component compose
b9r setup --component sysbox
b9r setup --component gvisor
```

Interactive maintenance marks installed packages, missing components and items that need attention (such as unmanaged executables or newer candidates). Software being installed does not guarantee its runtime is registered with Docker. The plain `b9r setup --status` format is unchanged. Setup reads `config.sh` first, asks which engine to install or update, and then asks for a runtime supported by that engine. Press Enter to reuse the saved selection. Use `skip` to keep that selection without maintaining its package. Setup refreshes APT metadata for selected APT packages and asks separately before installing or updating anything. Enter accepts a new installation (`[Y/n]`) and declines an update (`[y/N]`). On approved setup package installations, debconf runs without dialogs and `needrestart` lists affected services without restarting them. These options apply only to the APT invocation. Package scripts may still restart their own services. `runc` uses Docker's runc OCI runtime and needs no additional runtime package.

Use `--component` to manage an individual package. Package hooks can reload or restart services and interrupt workloads. Baibysitter does not require an empty Docker daemon for approved Sysbox or gVisor maintenance or for approved gVisor registration. Vendor errors still stop setup. Setup preserves APT conffiles and uses APT's no-removal option. Vendor packages can register a named runtime with Docker.

On Debian/Ubuntu amd64 or arm64, a fresh Docker installation uses the
[official Docker APT repository](https://docs.docker.com/engine/install/debian/)
and installs `docker-ce`, `docker-ce-cli`, `containerd.io`,
`docker-buildx-plugin`, and `docker-compose-plugin` together. The Engine and
CLI candidates must be at least 28.0 and Compose at least 2.33.1. Setup selects
current official APT candidates rather than fixing release versions in the
project; it pins those candidates for the approved transaction only. An existing
`docker.io` or `docker-ce` installation remains in its original package family.
Setup never automatically removes or replaces conflicting host packages, changes
the Docker repository for an existing engine, or overrides APT priorities. A missing Buildx is offered even when Docker itself is current: `docker-buildx` for Debian/Ubuntu's `docker.io`, or `docker-buildx-plugin` for `docker-ce`. A working Buildx installation is reused and operator approval is required for package changes. Sysbox CE uses the project's pinned, checksum-verified release package for amd64 or arm64 and never downgrades a newer version. Set `B9R_SYSBOX_PACKAGE` to an existing local release package to skip its download; the same pinned checksum is always verified before installation. gVisor prefers the official signed `runsc` release repository on Debian and Ubuntu, even when the distribution already supplies a package. If the official repository is missing, setup offers to add it with a dedicated signing key. It refreshes APT and checks that the effective candidate comes from the official release repository; if APT priorities still select a distribution candidate or the origin is ambiguous, setup stops instead of overriding administrator policy. It never downgrades an installed package. Declining the source or package transaction stops gVisor setup without falling back to an old distribution package. If automatic registration is unavailable, interactive setup can add the named runtime to the local Docker daemon and reload it with approval, while keeping any existing `runsc` entry. Software installed outside these packages stays under its original installer. See [Sysbox releases](https://github.com/nestybox/sysbox/releases) and the [gVisor installation guide](https://gvisor.dev/docs/user_guide/install/).

| Engine and runtime | Workspace support |
| --- | --- |
| Docker + Sysbox | Default |
| Docker + gVisor | Experimental. Setup requires the actual nested Docker workspace to start successfully with `runsc` on this host. |
| Docker + runc | runc runtime; DinD best effort. |

All three runtime choices support the Debian 13 default and Ubuntu 24.04 workspace images. The smoke probe reports basic command liveness separately from Docker-in-Docker (DinD) readiness and removes its own temporary workspace. DinD is required on Sysbox and experimental gVisor. On runc, an unsuccessful DinD attempt stops the partial daemon and reports Docker unavailable without failing an otherwise healthy workspace. No backend falls back to another Docker daemon.

Compose is installed with fresh Docker setups. It is required for workspaces,
the CLIProxyAPI service and the managed Squid proxy. Interactive `b9r setup` checks existing Docker installations and offers
to install a compatible plugin when needed. `b9r setup --status` reports the CLI plugin version;
`b9r setup --component compose` reuses a compatible plugin or offers to install
a suitable package from the existing Docker package family
(`docker-compose-plugin` for Docker CE, `docker-compose` on Debian or
`docker-compose-v2` on Ubuntu with `docker.io`). It requires Compose 2.33.1
or later for explicit gateway priority and refuses an older APT candidate. For
example, Debian 13's older distribution package does not meet this requirement;
use a compatible plugin from
[Docker's Compose installation guide](https://docs.docker.com/compose/install/linux/).
This component does not change existing workspace containers or data.

Without a controlling terminal, interactive setup reports component status and exits nonzero without installing packages. The checkout-only bootstrap needs no terminal. Run `b9r setup --check` to validate an already configured backend and save defaults without installing packages. Failed validation or testing leaves existing configuration intact.

A successful smoke test creates the gitignored `~/.baibysitter/config.sh` if it is absent. If you choose a different backend interactively, setup asks before replacing a file it generated. Edit a custom config file directly to change its saved defaults. Environment overrides take precedence, including explicit empty values, and leave existing saved defaults intact. An empty or unsupported value results in a validation error. Use `--status` for a read-only component inventory.

## HTTP proxy for workspaces

Baibysitter passes `images/workspace.env` to the container engine when creating a workspace. It sets `HTTP_PROXY`, `HTTPS_PROXY` and their lowercase variants for interactive shells and commands started with `b9r run`. `NO_PROXY` and `no_proxy` exclude loopback addresses and the internal HTTP and LLM proxy hostnames. The default images also install system APT proxy settings, so root and `sudo apt update` do not depend on preserving a user's environment. Starting an image without Baibysitter requires passing the environment file explicitly.

Build-time package downloads and updates do not depend on the workspace proxy, which starts after the image has been built. Compose passes the proxy URL to the workspace at runtime, and the `b9r-workspace-helper` entrypoint writes the APT configuration with normal permissions before starting nested Docker.

Managed Squid starts automatically during Docker workspace creation and is managed with Docker Compose 2.33.1 or later. Compose waits for the container to be running, not for Squid to accept requests. Squid listens on `b9r-workspaces:3128`, forwards through `b9r-internet-bridge`, and is not published on the host. The proxy is passwordless and uncached. HTTP and HTTPS CONNECT are default-denied except for domains in either of the native Squid allowlists. The active checkout's `proxies/squid/config/` directory (normally `~/.baibysitter/proxies/squid/config/`) contains:

- `squid.conf`: tracked Squid configuration.
- `allowlist-default`: tracked default domains (`.debian.org`, `.google.de`, and `.claude.ai`).
- `allowlist-custom`: ignored by Git, created empty if absent, preserved by setup and update.

Use native Squid syntax: `debian.org` permits exactly that hostname; `.debian.org` also permits its subdomains. Compose mounts only this directory read-only at `/etc/squid`; all three files must be readable by the Squid user on the Docker daemon host. This bind mount is intended for local Docker (for another daemon the source path refers to that daemon's filesystem, not the CLI machine). Use `b9r http-proxy list` to view both lists. `b9r http-proxy add DOMAIN [DOMAIN ...]` and `b9r http-proxy del DOMAIN [DOMAIN ...]` edit only the custom list (one literal domain per line), and reload a running proxy once per command. Add sorts and deduplicates the list; del removes exact lines. Use the same literal domain (including any leading dot) to delete it. With no running proxy, the custom list is saved for its next start. Edit the files directly and use `b9r http-proxy reload` to invoke Squid's native reconfigure, including when an editor atomically replaces a file. No container or image rebuild is required for policy edits. Git tracks changes to the first two files; commit or stash local edits before running `b9r update`. The update pulls the official image without restarting a live proxy; reload to apply updated policy. The policy controls requested HTTP and CONNECT destinations, not TLS content or all possible egress. For a live manual check, run from a disposable workspace:

```bash
b9r run -- curl -I --max-time 10 http://debian.org/
b9r run -- curl -I --max-time 10 https://claude.ai/
b9r run -- curl -I --max-time 10 https://www.debian.org/
# Both commands below must fail through Squid (unlisted name and suffix lookalike):
b9r run -- curl -fsSI --max-time 10 http://example.com/
b9r run -- curl -fsSI --max-time 10 https://notdebian.org/
# CONNECT is exercised by HTTPS; add a disposable approved domain, reload, test, then remove it:
b9r http-proxy add example.org
b9r http-proxy list
b9r run -- curl -I --max-time 10 https://example.org/
# Remove the exact custom domain:
b9r http-proxy del example.org
b9r run -- curl -fsSI --max-time 10 https://example.org/ # must fail
```

Also verify `b9r run --as root -- apt-get -o APT::Update::Error-Mode=any update` completes without proxy warnings, and that your policy remains after proxy restart and ordinary updates. Do not approve a newly required repository domain without reviewing it.

Baibysitter uses Canonical's official `docker.io/ubuntu/squid:7.7-26.10_edge` image and upstream Pebble entrypoint unchanged, with the mounted configuration at `/etc/squid/squid.conf`. No custom Squid image is built. Squid runs as `_daemon_` (uid 584792) and streams access logs to the container logs.

## LLM proxy

Workspaces have no direct internet access. In-workspace inference requires the LLM proxy and a provider sign-in; the proxy keeps that sign-in out of the workspace.

Interactive `b9r setup` runs the [setup hooks](../hooks/README.md#setup-hooks) after installing the common host packages, verifying the workspace backend and saving its configuration. The `10-llm-proxy` hook prepares and starts the CLIProxyAPI service. `b9r setup --check` remains read-only for the proxy. Use `b9r llm-proxy setup` to retry or configure it later:

```bash
b9r llm-proxy setup
b9r llm-proxy status
```

Proxy setup uses the selected engine and connection, and requires existing engine access and Docker Compose 2.33.1 or newer. Compose manages the service named `b9r-proxy-llm`; the external volume `b9r-proxy-llm-data` holds the config and provider sign-ins. Compose reconciles the service and waits for it to be running. On standard local Docker, a separate Compose-managed Socat relay publishes the host port; an explicit `--publish` that conflicts with the existing relay is rejected before start. Workspace inference keys are reconciled in the existing config. If management is already enabled, setup asks whether to change its password (`[y/N]`, default no); declining preserves the current settings. If it is disabled, setup prompts for a password, and an empty entry keeps management disabled.

| New proxy | Host publication |
| --- | --- |
| Docker via the standard local system socket | `127.0.0.1:8317` by default |
| `b9r llm-proxy setup --publish 127.0.0.1:18317` | Alternate IPv4 address and host port on standard local Docker only |
| `b9r llm-proxy setup --publish none` | No host port |
| Nonstandard Docker endpoints (including remote Docker) | No host port; an explicit address and port is rejected |

Every mapping targets relay port 8317 and forwards to CLIProxyAPI on `b9r-workspaces`. The relay requires Docker Compose 2.33.1 or newer. Ordinary setup does not publish OAuth callback ports; the [browser login command](#browser-login) opens one temporarily. Docker workspaces on `b9r-workspaces` reach the proxy directly at `http://b9r-proxy-llm:8317`, even with no host publication. The shared bridge allows workspaces to communicate with one another. It blocks direct access to other networks.

An explicit non-loopback bind can expose inference and any enabled management UI and API to other machines. Traffic is plain HTTP by default; Baibysitter does not configure firewalls or TLS. Docker versions before 28 have [additional loopback publishing limitations](https://docs.docker.com/engine/network/port-publishing/), and WSL reachability depends on its networking mode.

Fresh config is seeded from the [template](../proxies/cliproxyapi/config-template.yaml) with both the management dashboard and API disabled. Inference still requires a bearer API key. Setup replaces the placeholder with a random key in the private `/data/config.yaml`; obtain it from that file using your authorized engine access. Do not copy real credentials into the tracked template or share the config. Neither setup nor status displays credentials.

Status reports the relay's host publication and running state, the running state of CLIProxyAPI, and availability of a newer target image. Neither service has a periodic Docker healthcheck. Status does not pull or start either service, validate provider sign-ins, or test reachability from outside the Docker host. `b9r diag` does not fail solely because a proxy is unconfigured; a configured but stopped service or relay is reported as a failure.

On standard local Docker, `b9r update` uses Compose to update an existing running proxy when its image differs from the target. It pulls a missing target image before reconciling the service and does not provision or start an unconfigured or stopped proxy. Remote Docker is not changed. Compose reuses the external `b9r-proxy-llm-data` volume, and the separate Socat relay and its host binding stay unchanged. There is no data copy or automatic rollback. If Compose cannot start the service, the update reports a failure for inspection; after correcting the cause, use `b9r llm-proxy setup` to retry. The update does not test inference authentication.

Baibysitter does not require the running image to match the target image for normal configuration edits or workspace key revocation.

### Docker network layout

Docker workspaces attach to `b9r-workspaces`, an IPv4-only internal bridge in isolated gateway mode. They can reach one another and the LLM proxy on this bridge. The proxy also attaches to `b9r-internet-bridge` for its default route, with IPv4 forwarding disabled in the container. Each Compose-managed host publication relay attaches to both bridges and forwards only its configured TCP mapping. Docker Engine must support the isolated gateway mode and multiple network attachments at container creation; Docker Compose 2.33.1 or newer manages the relay service.

Workspace images still build on the Docker host. To use Docker-in-Docker without registry access, load images from the host into the inner daemon.

```bash
docker pull debian:13
docker image save debian:13 | b9r run -- docker load
b9r run -- docker run --rm --pull=never debian:13 cat /etc/debian_version
```

If an older outbound bridge exists, recreate the affected containers and the bridge explicitly. b9r refuses the old bridge. Preserve the `b9r-proxy-llm-data` volume to reuse the existing proxy configuration and provider sign-ins.

The [Compose integration fixture](../tests/llm-network/compose.yaml) uses the two bridges provisioned by b9r. GitHub Actions exercises the managed proxy with a local test upstream and checks isolation from an outer workspace and two nested Docker network modes before and after a Docker daemon restart.

### Workspace inference keys on standard local Docker

The general host package installation in interactive `b9r setup` ensures Python 3 with PyYAML is available for subsequent commands. Workspace key management additionally applies only to b9r-managed CLIProxyAPI on the standard local Docker socket and the managed `b9r-workspaces` bridge. It does not add a host mapping or configure remote Docker clients.

Both interactive `b9r setup` and explicit `b9r llm-proxy setup` reconcile running, owned workspaces on the bridge with a provisioned shell account. It does not start or replace workspaces; start any stopped workspaces you want to configure before rerunning setup. New workspaces receive their key on `b9r create` if the proxy is running. An absent proxy does not prevent normal creation; if key setup fails after the workspace was created, the workspace is retained and explicit proxy setup can repair delivery. `setup --check`, diagnostics and their probes never issue keys.

- **Provider contract:** use the OpenAI-compatible base URL `http://b9r-proxy-llm:8317/v1` and `Authorization: Bearer <workspace key>`. Read the single line from `/etc/b9r/inference-key` as the provisioned shell user (mode `0600`). Do not print it or put it in command-line arguments. In fresh Debian/Ubuntu images, interactive Bash exports the key as `B9R_LLM_API_KEY`; Pi's static `auth.json` references that variable, and `models.json` routes its built-in OpenAI provider to the proxy. The stock Codex CLI uses a static Responses provider pointing at the same proxy and variable. Claude Code uses the proxy's Anthropic Messages API at `http://b9r-proxy-llm:8317`, with `ANTHROPIC_AUTH_TOKEN` sourced from `B9R_LLM_API_KEY` (Bearer authentication). No provider login or key is stored in the workspace image. The static Pi catalog is not the proxy's actual catalog: select a model that the proxy offers; no CLI model is hard-coded.
- The private allowlist retains independent operator keys. The `b9r-ws.<name>.<container-id>.<random>` namespace is reserved for managed keys. Name and immutable container ID label the key; a 32-byte random suffix authenticates it. A workspace receives only its own inference key, never the independent operator key, the management password or upstream provider credentials.
- Repeated setup preserves working keys. `b9r rm` attempts to revoke the workspace key, but removal continues if the proxy is unavailable or the edit fails. An old key may still work until the next successful `b9r llm-proxy setup`, which prunes keys for removed workspaces. This also applies to direct Docker removals. A reused name does not inherit the previous credential.
- The editor stages a locked, compare-and-replace update of `access.api-keys` only, checks HTTP authentication after the proxy reloads, and restores the previous config on failed verification. It requires an independent inference key and refuses configuration it cannot edit safely (for example ambiguous YAML or nonstandard wiring). If an interrupted transaction is reported, preserve and inspect `/data/.b9r-management/original` in the proxy volume before retrying. Do not edit the config outside b9r while a proxy operation is running.
- In this pinned version, the opt-in usage queue can expose the literal client key in individual records when usage statistics and management are enabled. Treat that output as secret. Workspace provisioning does not enable reporting or management, install a collector, or maintain durable per-workspace totals.

### Change an existing Docker binding

```bash
b9r llm-proxy publish                  # publish 127.0.0.1:8317
b9r llm-proxy publish 127.0.0.1:18317  # change the host port
b9r llm-proxy publish 0.0.0.0:8317    # explicitly bind all IPv4 interfaces
b9r llm-proxy unpublish                # remove the host mapping
```

These commands apply only to a running Compose-managed proxy on the standard local Docker socket. Without an argument, `publish` selects `127.0.0.1:8317`; an explicit IPv4 address and port selects a different host bind. Inference and management share the same listener; publishing changes do not alter management settings. Rebinding reconciles only the Compose-managed Socat relay and leaves CLIProxyAPI, its data volume, config, keys, and provider sign-ins untouched. Compose waits for the relay to run and propagates host port binding failures; the caller checks the active mapping. With no host mapping, inference remains available directly from Docker workspaces on `b9r-workspaces`. Repeating the current binding is a no-op. Old direct container port mappings are not migrated.

If the replacement relay cannot start or bind its host port, the command reports the Compose error. Check `b9r llm-proxy status` and retry with an available bind. No host publication changes are supported for remote Docker.

### Management dashboard and API

When management is disabled, interactive proxy setup asks for a password without echoing it; press Enter to leave management disabled. When a password is already set, it asks whether to change it (`[y/N]`); Enter or `n` preserves the current setting. Answer `y` to enter a replacement, and leave the password empty to disable management. Without a controlling terminal, setup preserves existing management settings. Ctrl-C cancels setup.

Setup validates and atomically replaces the config before starting a stopped proxy. It preserves inference keys, provider sign-ins, the existing relay bind, volume data, and unrelated YAML settings. If the config cannot be safely edited or written, setup does not start the proxy. If startup or ordinary port readiness fails, the selected settings remain in the config; rerun setup to apply a different password or disable management. No management-specific reachability check is performed.

A non-empty password enables the upstream management API and dashboard; an empty response disables both. After setup, `b9r setup` and `b9r llm-proxy setup` print configured provider groups and the models exposed by `/v1/models`. If no models are available, use `b9r llm-proxy exec -- --codex-device-login` for Codex or `b9r llm-proxy login claude` for Anthropic/Claude on local Docker. See the [CLIProxyAPI provider and login documentation](https://github.com/router-for-me/CLIProxyAPI). Inference and management use the same listener. To change an existing host mapping, use the separate `b9r llm-proxy publish` command; setup leaves an existing relay bind unchanged.

After setting a non-empty management password, setup prints the dashboard URL if a host mapping is available. For a wildcard bind it prints the local loopback URL. The dashboard is at `http://localhost:8317/management.html` for the default loopback bind. The API requires the management password. The dashboard page itself is not password-protected.

### Browser login

Run this on the Docker host. Under WSL, run it from Debian and open the
printed URL in your Windows browser. A management password is not required.

```bash
b9r llm-proxy login codex       # browser callback: localhost:1455/auth/callback
b9r llm-proxy login claude      # browser callback: localhost:54545/callback
b9r llm-proxy login antigravity # browser callback: localhost:51121/oauth-callback
```

Open the URL printed by CLIProxyAPI and wait for its sign-in confirmation.
The command requires an interactive terminal, a running managed proxy, and the
standard local Docker socket with Docker 28 or newer. It reserves only the
selected callback port on `127.0.0.1` for the duration of the login. If another
program already uses that port, close it or use the provider's alternative login
method. The callback relay and login process run outside the workspace network;
the running proxy and any host mapping for port 8317 are unchanged. The login
saves credentials in the existing proxy volume. Don't share or record the
login URL, callback URL, or sign-in output.

For Codex, device login still works without a callback port:
`b9r llm-proxy exec -- --codex-device-login --no-browser`.

### Run upstream CLIProxyAPI commands

```bash
b9r llm-proxy exec --help
b9r llm-proxy exec --codex-device-login --no-browser
b9r llm-proxy exec --claude-login
```

`exec` runs the CLIProxyAPI binary in the running, managed Docker proxy. It defaults to `--config /data/config.yaml`; arguments after `exec [--]` go directly to the binary, including an explicit upstream `--config` if you need a different file. It does not run a shell, filter provider flags, or start a stopped proxy. Use `exec --help` for the flags supported by the installed version.

Run sign-in commands from a terminal and do not record or share their output. Some upstream commands can modify config or credentials, and some login failures exit zero; check CLIProxyAPI's completion message. Raw `exec` does not publish callback ports. Use a provider's device flow when available or use the separate [browser login command](#browser-login) for supported providers. See [workspace inference keys](#workspace-inference-keys-on-standard-local-docker) for guest authentication and static Pi configuration.

## Uninstall manually

These steps remove the user-local `b9r` installation. They do **not** stop or remove workspaces, forwarding relays, images, networks, or proxies and their data. Published ports remain active if their containers are running. To remove workspaces or forwarding rules, back up any data you need and use `b9r rm --name NAME` or `b9r unforward HOST_PORT` for the specific resources **before** removing the CLI. `b9r rm` deletes the workspace's local data. Leave Docker, Sysbox, and other shared host packages alone.

1. Back up `~/.baibysitter/config.sh`, any local update hooks, and other local changes you want to keep. Make sure no `b9r` setup or update is running.
2. Check `readlink "$HOME/.local/bin/b9r"`. If it points to `$HOME/.baibysitter/b9r`, remove just that link with `rm -- "$HOME/.local/bin/b9r"`.
3. Remove the generated `# baibysitter active workspace` block from `~/.bashrc` and the `# baibysitter zsh integration` block from `${ZDOTDIR:-$HOME}/.zshrc`, if present. Remove the `# baibysitter PATH` block only if no other tools rely on it to find `~/.local/bin`.
4. Move `~/.baibysitter` to an unused backup path, such as `~/.baibysitter.backup`, or delete it once you no longer need its contents. Optionally remove `~/.b9r-install.lock` and `${XDG_CACHE_HOME:-$HOME/.cache}/baibysitter/update-notice`.
5. Open a new shell to clear the loaded `b9r` function and completion. To reinstall, follow the [quick start](../README.md#quick-start), including interactive setup to restore the shell integration.

## Git SSH access for Docker workspaces

Interactive `b9r setup` and `b9r update` build the Git binary for all workspace images. `b9r create` uses it and starts the Git proxy when the local operator has OpenSSH or PEM keys. Workspace images include the Git client, and the proxy verifies upstream host keys using the operator's `known_hosts` files. See the [Git proxy configuration](../proxies/git/README.md) for SSH directory overrides and the access shared by workspaces.
