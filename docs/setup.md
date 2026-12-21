# Host setup

### New Baibysitter installation on Debian or Ubuntu

Install prerequisites yourself, for example `sudo apt update && sudo apt install curl git`. Run the streamed bootstrap as your regular user. It only creates a full checkout at `~/.baibysitter` and prints the next command; it never installs packages, runs setup, updates an existing checkout, or changes your command link or PATH. Missing Git is an error, not an offer to install it. jq is not a bootstrap prerequisite.

Then run setup explicitly from a terminal:

```bash
"$HOME/.baibysitter/b9r" setup
```

On Debian/Ubuntu, setup without a saved `config.sh` shows the first-host plan with the APT package versions (plus dependencies), services, checkout, command/PATH changes, and any Docker group access. That group grants root-level host access.

Use **1** to change the engine or **2** to change the runtime. Docker + Sysbox is the suggested workspace backend; Docker + builtin, Docker with already registered gVisor, and experimental rootless Podman + builtin are also available. Switching to Podman selects builtin automatically and removes Docker and Sysbox from the plan. After approval, setup verifies that an existing Podman backend is local and rootless, then reuses it without reinstalling or upgrading it. Podman needs existing subordinate UID/GID ranges; the plan includes uidmap if its helpers are missing.

Setup recalculates and displays the plan after each change. Answer `y` or `yes` to apply the current valid plan. `n`, Enter at the main menu, EOF, or no controlling terminal leaves the host unchanged. Sudo can still ask for your password after approval.

Setup reuses an existing accessible local Docker daemon without upgrading its packages. Setup does not set Docker's daemon-wide default runtime. Baibysitter offers to install a missing Sysbox runtime even if Docker has running or stopped containers. The vendor package may add network settings and restart Docker, which can interrupt workloads. If it needs a restart and finds containers, it can refuse installation or skip the restart, leaving the runtime unavailable. Baibysitter does not stop or remove existing containers to make the installation succeed. If the vendor step fails, setup stops; review the error, select builtin or an already registered runtime, or arrange vendor maintenance separately. The first-host plan does not refresh APT lists. If setup is declined or fails, the downloaded checkout and any completed approved steps remain; this is not successful host setup. Review the error and rerun `"$HOME/.baibysitter/b9r" setup`. If group enrollment already happened, start a new login session first. Successful interactive setup creates the command link at `~/.local/bin/b9r` and adds PATH wiring for Bash or Zsh (other shells need a manual PATH entry). Start a new login session after success to pick up PATH and Docker group changes. Setup from a development checkout never redirects the installed link or edits shell PATH.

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

Docker uses the host's available `docker.io` package for a new installation or updates the existing `docker-ce` package through its configured source. Podman uses the configured `podman` package. Sysbox CE uses the project's pinned, checksum-verified release package for amd64 or arm64 and never downgrades a newer version. gVisor uses the signed `runsc` package from configured APT sources. If automatic registration is unavailable, interactive setup can add the named runtime to the local Docker daemon and reload it with approval, while keeping any existing `runsc` entry. If no candidate is available, setup offers to add the official stable APT source with a dedicated signing key. Software installed outside these packages stays under its original installer. See [Sysbox releases](https://github.com/nestybox/sysbox/releases) and the [gVisor installation guide](https://gvisor.dev/docs/user_guide/install/).

| Engine and runtime | Workspace support |
| --- | --- |
| Docker + Sysbox | Default |
| Docker + gVisor | Experimental. Setup requires the actual nested Docker workspace to start successfully with `runsc` on this host. |
| Docker + builtin | Debian workspace with Docker's default runtime |
| Podman + builtin | Experimental. Plain Debian workspace with Podman's default runtime. |

Choose `podman` and `builtin` for a plain Debian workspace. With `builtin`, you can create, list, enter, and remove workspaces, but the workspace contains no inner Docker daemon. Sysbox and experimental gVisor use the separate Docker-in-Docker image. The smoke probe creates a uniquely named workspace, checks that a command runs (or that the inner Docker daemon starts), and removes its own container. Switching engines leaves existing workspaces in their original engine. Use both environment overrides to work with a previous backend, for example `B9R_ENGINE=docker B9R_RUNTIME=sysbox b9r list`.

Without a controlling terminal, interactive setup reports component status and exits nonzero without installing packages. The checkout-only bootstrap needs no terminal. Run `b9r setup --check` to validate an already configured backend and save defaults without installing packages. Failed validation or testing leaves existing configuration intact.

A successful smoke test creates the gitignored `~/.baibysitter/config.sh` if it is absent. If you choose a different backend interactively, setup asks before replacing a file it generated. Edit a custom config file directly to change its saved defaults. Environment overrides take precedence, including explicit empty values, and leave existing saved defaults intact. An empty or unsupported value results in a validation error. Use `--status` for a read-only component inventory.

## LLM proxy helper

`b9r setup` and `b9r setup --check` ensure that `b9r-proxy-llm` is running after the workspace smoke test. The first run may pull the pinned CLIProxyAPI image. The helper uses the selected engine's default runtime. Its configuration and sign-ins persist in the engine's `b9r-proxy-llm-data` volume. A new volume is initialized from [`proxies/cliproxyapi/config-template.yaml`](../proxies/cliproxyapi/config-template.yaml). You can replace its API-key placeholder; if left unchanged, setup generates a random key. Do not commit real credentials from this file. The template enables the control-panel routes and sets `management.allow-remote: true`, which permits management requests from non-localhost addresses; this affects management endpoints only, not inference API access. Its template password is the placeholder `changeme`; for a fresh volume, interactive mode asks for a replacement and pressing Enter or running without a terminal generates a random password instead. Setup prints generated passwords with the dashboard URL `http://localhost:8317/management.html`. Management traffic is plain HTTP. Setup keeps an existing managed container and starts it again if it was stopped; it does not replace existing configuration. `b9r diag` inspects the helper's container status and reports a missing or stopped helper.

A new Docker proxy joins the managed `b9r-workspaces` bridge, so Docker workspaces on that bridge can reach `http://b9r-proxy-llm:8317`. The bridge allows ordinary outbound Internet access; it does not isolate workspaces from one another or enforce an egress policy.

When the selected Docker endpoint uses the standard local system socket, a new proxy publishes `0.0.0.0:8317/tcp` directly. Other Docker endpoints and Podman do not get a host port binding. Docker reports any port conflict at container start. Setup does not change the network or port bindings of an existing proxy. To apply the current defaults to an older installation, deliberately remove only the managed proxy container on the intended engine and run setup again. Keep the `b9r-proxy-llm-data` volume if you want to retain configuration and sign-ins. Setup does not migrate existing workspaces either.

The published port is not restricted to localhost. On WSL2 NAT, Windows localhost access is typical but LAN access depends on WSL networking; native Linux and mirrored WSL may expose it to the LAN. Baibysitter does not change firewalls or encrypt traffic on this port. The inference API requires its API key.

During first interactive setup, choose a strong, unique management password for the dashboard or press Enter to generate one. When a fresh volume is initialized without a terminal (`b9r setup --check`), setup generates and prints a password. A password explicitly entered by the operator is not printed. A new-volume password is staged into the initial config before the proxy starts; it is not placed in Docker command arguments. With local publication, the dashboard is at `http://127.0.0.1:8317/management.html`. Enabling it sets `management.allow-remote: true` so requests through Docker are accepted. The endpoints require the password but are reachable over plain HTTP, including from the shared workspace bridge.

To connect a Codex account from Docker, run:

```bash
docker exec -it b9r-proxy-llm /CLIProxyAPI/CLIProxyAPI --config /data/config.yaml --codex-device-login
```

Use `podman exec` with the Podman backend. Run the device login once for this volume. Workspace client authentication and Pi configuration are not provisioned yet.
