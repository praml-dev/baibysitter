# Host setup

### New Baibysitter installation on Debian or Ubuntu

Install prerequisites yourself, for example `sudo apt update && sudo apt install curl git`. Run the streamed bootstrap as your regular user. It only creates a full checkout at `~/.baibysitter` and prints the next command; it never installs packages, runs setup, updates an existing checkout, or changes your command link or PATH. Missing Git is an error, not an offer to install it. jq is not a bootstrap prerequisite.

Then run setup explicitly from a terminal:

```bash
"$HOME/.baibysitter/b9r" setup
```

On Debian/Ubuntu, setup without a saved `config.sh` shows the first-host plan with the APT package versions (plus dependencies), services, checkout, command/PATH changes, and any Docker group access. That group grants root-level host access.

Use **1** to change the engine or **2** to change the runtime. Docker + Sysbox is the suggested workspace backend; Docker + builtin, Docker + experimental gVisor, and experimental rootless Podman + builtin are also available. Switching to Podman selects builtin automatically and removes Docker and Sysbox from the plan. After approval, setup verifies that an existing Podman backend is local and rootless, then reuses it without reinstalling or upgrading it. Podman needs existing subordinate UID/GID ranges; the plan includes uidmap if its helpers are missing.

Setup recalculates and displays the plan after each change. Answer `y` or `yes` to apply the current valid plan. `n`, Enter at the main menu, EOF, or no controlling terminal leaves the host unchanged. Sudo can still ask for your password after approval.

Setup reuses an existing accessible local Docker daemon without upgrading its packages. It includes a missing Buildx plugin in the approved APT plan for package-managed Docker, and installs it together with Docker on a fresh host. A working plugin or an externally managed Docker installation is left alone. Setup does not set Docker's daemon-wide default runtime. Baibysitter offers to install a missing Sysbox runtime even if Docker has running or stopped containers. The vendor package may add network settings and restart Docker, which can interrupt workloads. If it needs a restart and finds containers, it can refuse installation or skip the restart, leaving the runtime unavailable. Baibysitter does not stop or remove existing containers to make the installation succeed. If the vendor step fails, setup stops; review the error, select builtin or an already registered runtime, or arrange vendor maintenance separately. The first-host plan does not refresh APT lists except when maintaining gVisor: its official release candidate is discovered after approval of the plan and the source and package each require separate approval. An already registered gVisor managed outside APT is reused without package changes. If setup is declined or fails, the downloaded checkout and any completed approved steps remain; this is not successful host setup. Review the error and rerun `"$HOME/.baibysitter/b9r" setup`. If group enrollment already happened, start a new login session first. Successful interactive setup creates the command link at `~/.local/bin/b9r` and adds PATH wiring for Bash or Zsh (other shells need a manual PATH entry). Bash workspace integration is installed in `~/.bashrc` regardless of the login shell. If Zsh is available, setup also installs the native integration in `${ZDOTDIR:-$HOME}/.zshrc`. Start a new login session after success to pick up PATH and Docker group changes. Setup from a development checkout never redirects the installed link or edits shell PATH.

### Other hosts, backends, and existing checkouts

The bootstrap has the same checkout-only behavior on every host and on retries. Use `b9r update` explicitly for updates. On other hosts or checkouts with saved configuration, interactive setup keeps its existing per-component maintenance prompts. Setup checks access after engine installation. For the standard local Docker socket, it offers to add your account to the `docker` group when needed. This grants root-level access and requires an explicit yes. Setup uses the group for its own smoke test after checking it with `sg`. Run `newgrp docker` or sign out and back in to enable Docker in your existing shell. `b9r setup --check` only verifies access and never changes group membership. [Docker's post-install guide](https://docs.docker.com/engine/install/linux-postinstall/)

Local rootless Podman uses subordinate user and group IDs. Setup offers to install the Debian `uidmap` helpers when they are missing and checks mappings with `getsubids` when available. If ranges are missing, have the host administrator assign ranges that do not overlap existing assignments. [Podman rootless mode](https://docs.podman.io/en/stable/markdown/podman.1.html#rootless-mode)

```bash
b9r setup
b9r setup --status
b9r setup --component docker
b9r setup --component podman
b9r setup --component sysbox
b9r setup --component gvisor
```

Setup reports installed packages or executable versions. It reads `config.sh` first, asks which engine to install or update, and then asks for a runtime supported by that engine. Press Enter to reuse the saved selection. Use `skip` to keep that selection without maintaining its package. Setup refreshes APT metadata for selected APT packages and asks separately before installing or updating anything. Enter accepts a new installation (`[Y/n]`) and declines an update (`[y/N]`). On approved setup package installations, debconf runs without dialogs and `needrestart` lists affected services without restarting them. These options apply only to the APT invocation. Package scripts may still restart their own services. `builtin` uses the engine's default OCI runtime and needs no additional runtime package.

Use `--component` to manage an individual package. Package hooks can reload or restart services and interrupt workloads. Baibysitter does not require an empty Docker daemon for approved Sysbox or gVisor maintenance or for approved gVisor registration. Vendor errors still stop setup. Setup preserves APT conffiles and uses APT's no-removal option. Vendor packages can register a named runtime with Docker.

Docker uses the host's available `docker.io` package for a new installation or updates the existing `docker-ce` package through its configured source. A missing Buildx is offered even when Docker itself is current: `docker-buildx` for Debian/Ubuntu's `docker.io`, or `docker-buildx-plugin` for `docker-ce`. A working Buildx installation is reused and operator approval is required for package changes. Podman uses the configured `podman` package. Sysbox CE uses the project's pinned, checksum-verified release package for amd64 or arm64 and never downgrades a newer version. gVisor prefers the official signed `runsc` release repository on Debian and Ubuntu, even when the distribution already supplies a package. If the official repository is missing, setup offers to add it with a dedicated signing key. It refreshes APT and checks that the effective candidate comes from the official release repository; if APT priorities still select a distribution candidate or the origin is ambiguous, setup stops instead of overriding administrator policy. It never downgrades an installed package. Declining the source or package transaction stops gVisor setup without falling back to an old distribution package. If automatic registration is unavailable, interactive setup can add the named runtime to the local Docker daemon and reload it with approval, while keeping any existing `runsc` entry. Software installed outside these packages stays under its original installer. See [Sysbox releases](https://github.com/nestybox/sysbox/releases) and the [gVisor installation guide](https://gvisor.dev/docs/user_guide/install/).

| Engine and runtime | Workspace support |
| --- | --- |
| Docker + Sysbox | Default |
| Docker + gVisor | Experimental. Setup requires the actual nested Docker workspace to start successfully with `runsc` on this host. |
| Docker + builtin | Docker's default runtime; DinD best effort. |
| Podman + builtin | Experimental. Podman's default runtime; DinD best effort. |

All four backends support the Debian 13 default and Ubuntu 24.04 workspace images. The smoke probe reports basic command liveness separately from Docker-in-Docker (DinD) readiness and removes its own temporary workspace. DinD is required on Sysbox and experimental gVisor. On builtin, an unsuccessful DinD attempt stops the partial daemon and reports Docker unavailable without failing an otherwise healthy workspace. No backend falls back to another Docker daemon. Switching engines leaves existing workspaces in their original engine. Use both environment overrides to work with a previous backend, for example `B9R_ENGINE=docker B9R_RUNTIME=sysbox b9r list`.

Without a controlling terminal, interactive setup reports component status and exits nonzero without installing packages. The checkout-only bootstrap needs no terminal. Run `b9r setup --check` to validate an already configured backend and save defaults without installing packages. Failed validation or testing leaves existing configuration intact.

A successful smoke test creates the gitignored `~/.baibysitter/config.sh` if it is absent. If you choose a different backend interactively, setup asks before replacing a file it generated. Edit a custom config file directly to change its saved defaults. Environment overrides take precedence, including explicit empty values, and leave existing saved defaults intact. An empty or unsupported value results in a validation error. Use `--status` for a read-only component inventory.

## HTTP proxy for workspaces

The default root filesystem configures standard `HTTP_PROXY`, `HTTPS_PROXY`, lowercase variants, and loopback `NO_PROXY` for every workspace, regardless of engine. It also installs system APT proxy settings, so root and `sudo apt update` do not depend on preserving a user's environment. Existing workspaces are not changed; recreate only through an explicitly requested operation to receive these settings.

Managed Squid currently starts automatically only for Docker workspace creation. It listens on `b9r-workspaces:3128`, forwards through `b9r-internet-bridge`, and is not published on the host. The proxy is passwordless, uncached, and intentionally unrestricted: no client, port, or destination filtering. Anyone able to reach it can use it as an unrestricted forward proxy. Startup/readiness failures prevent completion of new Docker workspace creation. `b9r update` refreshes the local Canonical image tag with `--pull` without restarting or replacing a live proxy container; a later proxy-container creation uses the refreshed image.

**Podman caveat:** Podman workspaces receive the same environment and APT configuration, but this increment does not provision or connect a managed Squid proxy for Podman. The configured hostname may therefore be unreachable. Porting the Docker proxy lifecycle to Podman is a separate future increment; this shared default-rootfs behavior is an explicit operator decision, not a claim of working Podman egress.

The image is Canonical's official `docker.io/ubuntu/squid:7.7-26.10_edge` tag, without a digest pin. The image uses Pebble as its entrypoint and runs as `_daemon_` (uid 584792); Baibysitter installs `/etc/squid/squid.conf` and checks Pebble's Squid service status without relying on a shell inside the image.

## Optional LLM proxy

`b9r setup` and `b9r setup --check` cover only the host and workspace. They never pull, configure, or start the proxy. After host setup, opt in explicitly:

```bash
b9r llm-proxy setup
b9r llm-proxy status
```

Proxy setup uses the selected engine and connection, and requires existing engine access. It can pull the pinned CLIProxyAPI image. Its named container is `b9r-proxy-llm`, and `b9r-proxy-llm-data` holds the config and provider sign-ins. Setup starts an existing managed container without recreating it or changing its bindings or provider sign-ins. On standard local Docker it reconciles workspace inference keys in the existing config. An explicit `--publish` that conflicts with the existing container is rejected before start. Existing management settings, including any earlier dashboard or API exposure, are left unchanged.

| New proxy | Host publication |
| --- | --- |
| Docker via the standard local system socket | `127.0.0.1:8317` by default |
| `b9r llm-proxy setup --publish 127.0.0.1:18317` | Alternate IPv4 address and host port on standard local Docker only |
| `b9r llm-proxy setup --publish none` | No host port |
| Podman or nonstandard Docker endpoints (including remote Docker) | No host port; an explicit address and port is rejected |

Every mapping targets inference port 8317 inside the container. Setup does not publish separate OAuth callback listeners. Docker workspaces on `b9r-workspaces` reach the proxy at `http://b9r-proxy-llm:8317` even with no host publication. The shared bridge allows workspaces to communicate with one another. It blocks direct access to other networks.

An explicit non-loopback bind can expose inference and any enabled management UI and API to other machines. Traffic is plain HTTP by default; Baibysitter does not configure firewalls or TLS. Docker versions before 28 have [additional loopback publishing limitations](https://docs.docker.com/engine/network/port-publishing/), and WSL reachability depends on its networking mode.

Fresh config is seeded from the [template](../proxies/cliproxyapi/config-template.yaml) with both the management dashboard and API disabled. Inference still requires a bearer API key. Setup replaces the placeholder with a random key in the private `/data/config.yaml`; obtain it from that file using your authorized engine access. Do not copy real credentials into the tracked template or share the config. Neither setup nor status displays credentials.

Status reports publication, availability of a newer target image, and whether the container is running and accepting connections on port 8317. It does not pull or start the proxy, validate provider sign-ins, or test host reachability. An unconfigured proxy is optional and does not fail `b9r diag`; a configured but stopped or unready proxy is reported as a failure.

On standard local Docker, `b9r update` also updates an existing running Baibysitter-managed proxy when its image differs from the target. Retry the operation with `b9r update`. It pulls a missing target image before interrupting service and does not provision or start an unconfigured or stopped proxy. Remote Docker and Podman are not changed. The replacement keeps the bind and bridge and mounts the existing `b9r-proxy-llm-data` volume directly. There is no data copy or automatic rollback. If the new proxy fails to start or its TCP port does not become ready, the update reports a failure and attempts to leave it stopped for inspection. The update does not test inference authentication. After correcting the cause, use `b9r llm-proxy setup` to start the replacement.

Baibysitter does not require the running image to match the target image for normal configuration edits or workspace key revocation.

### Docker network layout

Docker workspaces attach to `b9r-workspaces`, an IPv4-only internal bridge in isolated gateway mode. They can reach one another and the LLM proxy on this bridge. The proxy also attaches to `b9r-internet-bridge` for its default route, with IPv4 forwarding disabled in the container. Host-to-workspace forwarding relays attach to both bridges when explicitly configured. They forward only their configured TCP mapping. Docker Engine must support the isolated gateway mode and multiple network attachments at container creation.

Workspace images still build on the Docker host. To use Docker-in-Docker without registry access, load images from the host into the inner daemon.

```bash
docker pull debian:13
docker image save debian:13 | b9r run -- docker load
b9r run -- docker run --rm --pull=never debian:13 cat /etc/debian_version
```

If an older outbound bridge exists, recreate the affected containers and the bridge explicitly. b9r refuses the old bridge. Preserve the `b9r-proxy-llm-data` volume to reuse the existing proxy configuration and provider sign-ins.

The [Compose integration fixture](../tests/llm-network/compose.yaml) uses the two bridges provisioned by b9r. GitHub Actions exercises the managed proxy with a local test upstream and checks isolation from an outer workspace and two nested Docker network modes before and after a Docker daemon restart.

### Workspace inference keys on standard local Docker

Install `python3-yaml` on the host before explicit proxy setup (`sudo apt install python3-yaml` on Debian/Ubuntu); setup uses it to edit management settings. Workspace key management additionally applies only to b9r-managed CLIProxyAPI on the standard local Docker socket and the managed `b9r-workspaces` bridge. It does not add a host mapping or configure Podman or remote Docker clients.

Explicit `b9r llm-proxy setup` reconciles running, owned workspaces on the bridge with a provisioned shell account. It does not start or replace workspaces; start any stopped workspaces you want to configure before rerunning setup. New workspaces receive their key on `b9r create` if the proxy is running. An absent proxy does not prevent normal creation; if key setup fails after the workspace was created, the workspace is retained and explicit proxy setup can repair delivery. Routine host setup, `setup --check`, diagnostics and their probes never issue keys.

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

These commands apply only to a running Baibysitter proxy on the standard local Docker socket. Without an argument, `publish` selects `127.0.0.1:8317`; an explicit IPv4 address and port selects a different host bind. Inference and management share the same listener; publishing changes do not alter management settings. Rebinding briefly interrupts service while Docker recreates the container with the **same local image and named data volume**, preserving config, keys, and sign-ins. With no host mapping, inference remains available from Docker workspaces on `b9r-workspaces`. Repeating the current binding is a no-op. Custom container settings, extra mappings or network attachments, and changes outside the data volume are not automatically migrated.

If the replacement cannot start or pass its readiness check, Baibysitter attempts to restore the previous container and bind. If restoration fails or the command is interrupted leaving a `b9r-proxy-llm-previous` or `b9r-proxy-llm-replacement` container, inspect those containers on the same daemon before retrying. Keep the original and the `b9r-proxy-llm-data` volume until the bind and service are verified. No host publication changes are supported for Podman or remote Docker.

### Management dashboard and API

Every explicit `b9r llm-proxy setup` asks once for a management password without echoing it. Enter a non-empty password to enable management or rotate its password; press Enter to disable management. End-of-file or no controlling terminal behaves like an empty response, while Ctrl-C cancels setup. The prompt applies whether setup is creating, starting, or reusing a proxy.

Setup validates and atomically replaces the config before starting a stopped proxy. It preserves inference keys, provider sign-ins, the host bind, volume data, and unrelated YAML settings. If the config cannot be safely edited or written, setup does not start the proxy. If startup or ordinary port readiness fails, the selected settings remain in the config; rerun setup to apply a different password or disable management. No management-specific reachability check is performed.

A non-empty password enables the upstream management API and dashboard; an empty response disables both. Inference and management use the same listener. To choose a host mapping, use the separate `b9r llm-proxy publish` command; setup does not change an existing proxy's bind.

With a host mapping, the dashboard is at `http://localhost:8317/management.html` for the default loopback bind. The API requires the management password. The dashboard page itself is not password-protected.

### Run upstream CLIProxyAPI commands

```bash
b9r llm-proxy exec --help
b9r llm-proxy exec --codex-device-login --no-browser
b9r llm-proxy exec --claude-login
```

`exec` runs the CLIProxyAPI binary in the running, managed Docker or Podman proxy. It defaults to `--config /data/config.yaml`; arguments after `exec [--]` go directly to the binary, including an explicit upstream `--config` if you need a different file. It does not run a shell, filter provider flags, or start a stopped proxy. Use `exec --help` for the flags supported by the installed version.

Run sign-in commands from a terminal and do not record or share their output. Some upstream commands can modify config or credentials, and some login failures exit zero; check CLIProxyAPI's completion message. Baibysitter does not add callback listeners or publish ports for login. Use a provider's device flow when available; other flows may require their own callback access. See [workspace inference keys](#workspace-inference-keys-on-standard-local-docker) for guest authentication and static Pi configuration.
