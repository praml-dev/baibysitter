# Host setup

### Fresh Debian on WSL2 (Docker + Sysbox)

After refreshing Debian’s APT metadata, run the installer as your regular user from a terminal. On a fresh Debian WSL2 installation with the default Docker + Sysbox backend, it checks prerequisites and shows one plan: the APT package versions (plus dependencies), the verified Sysbox release, possible service restarts, the checkout and PATH changes, and Docker group access. That group grants root-level host access. Answer `y` or `yes` to apply the entire plan; Enter, any other answer, or no controlling terminal leaves the host unchanged. Sudo can still ask for your password after approval.

The fresh path does not upgrade an existing engine or refresh package lists. If APT cannot install the planned versions, the installer stops. If an apply step fails, changes already applied remain; review the error and use `b9r setup` from the installed checkout if it was created. Start a new WSL session after a successful run to load the PATH and Docker group membership.

### Other hosts, backends, and existing checkouts

Run the installer as your regular user. The existing installer path offers to install missing Git and jq packages using APT and sudo. On an unattended host, install both in advance. The bootstrap clones into `~/.baibysitter` or runs the existing fast-forward updater, links `b9r`, and calls setup. Setup checks access after engine installation. For the standard local Docker socket, it offers to add your account to the `docker` group when needed. This grants root-level access and requires an explicit yes. Setup uses the group for its own smoke test after checking it with `sg`. Run `newgrp docker` or sign out and back in to enable Docker in your existing shell. `b9r setup --check` only verifies access and never changes group membership. [Docker's post-install guide](https://docs.docker.com/engine/install/linux-postinstall/)

Local rootless Podman uses subordinate user and group IDs. Setup offers to install the Debian `uidmap` helpers when they are missing and checks mappings with `getsubids` when available. If ranges are missing, have the host administrator assign ranges that do not overlap existing assignments. [Podman rootless mode](https://docs.podman.io/en/stable/markdown/podman.1.html#rootless-mode)

```bash
b9r setup
b9r setup --status
b9r setup --component docker
b9r setup --component podman
b9r setup --component sysbox
b9r setup --component gvisor
```

Setup reports installed packages or executable versions. It reads `config.sh` first, asks which engine to install or update, and then asks for a runtime supported by that engine. Press Enter to reuse the saved selection. Use `skip` to keep that selection without maintaining its package. Setup refreshes APT metadata for selected APT packages and asks separately before installing or updating anything. Enter accepts a new installation (`[Y/n]`) and declines an update (`[y/N]`). On approved Git or setup package installations, debconf runs without dialogs and `needrestart` lists affected services without restarting them. These options apply only to the APT invocation. Package scripts may still restart their own services. `builtin` uses the engine's default OCI runtime and needs no additional runtime package.

Use `--component` to manage an individual package. Package hooks can reload or restart services. Sysbox and gVisor maintenance stops if the standard local Docker daemon has containers or cannot be inspected. Setup preserves APT conffiles and uses APT's no-removal option. Vendor packages can register a named runtime with Docker.

Docker uses the host's available `docker.io` package for a new installation or updates the existing `docker-ce` package through its configured source. Podman uses the configured `podman` package. Sysbox CE uses the project's verified v0.7.2 package for amd64 or arm64, checks its release SHA-256, and never downgrades a newer version. gVisor uses the signed `runsc` package from configured APT sources. If automatic registration is unavailable, interactive setup can add the named runtime to the local Docker daemon and reload it with approval, while keeping any existing `runsc` entry. If no candidate is available, setup offers to add the official stable APT source with a dedicated signing key. Software installed outside these packages stays under its original installer. See the [Sysbox v0.7.2 release](https://github.com/nestybox/sysbox/releases/tag/v0.7.2) and the [gVisor installation guide](https://gvisor.dev/docs/user_guide/install/).

| Engine and runtime | Workspace support |
| --- | --- |
| Docker + Sysbox | Default |
| Docker + gVisor | Experimental. Setup requires the actual nested Docker workspace to start successfully with `runsc` on this host. |
| Docker + builtin | Debian workspace with Docker's default runtime |
| Podman + builtin | Experimental. Plain Debian workspace with Podman's default runtime. |

Choose `podman` and `builtin` for a plain Debian workspace. With `builtin`, you can create, list, enter, and remove workspaces, but the workspace contains no inner Docker daemon. Sysbox and experimental gVisor use the separate Docker-in-Docker image. The smoke probe creates a uniquely named workspace, checks that a command runs (or that the inner Docker daemon starts), and removes its own container. Switching engines leaves existing workspaces in their original engine. Use both environment overrides to work with a previous backend, for example `B9R_ENGINE=docker B9R_RUNTIME=sysbox b9r list`.

Without a controlling terminal, the bootstrap reports component status and defers interactive setup. Run `b9r setup --check` to validate an already configured backend and save defaults without installing packages. Failed validation or testing leaves existing configuration intact.

A successful smoke test creates the gitignored `~/.baibysitter/config.sh` if it is absent. If you choose a different backend interactively, setup asks before replacing a file it generated. Edit a custom config file directly to change its saved defaults. Environment overrides take precedence, including explicit empty values, and leave existing saved defaults intact. An empty or unsupported value results in a validation error. Use `--status` for a read-only component inventory.

## LLM proxy helper

`b9r setup` and `b9r setup --check` ensure that `b9r-proxy-llm` is running after the workspace smoke test. The first run may pull the pinned CLIProxyAPI image. The helper uses the selected engine's default runtime. Its configuration and sign-ins persist in the engine's `b9r-proxy-llm-data` volume. Setup keeps an existing managed container and starts it again if it was stopped. `b9r diag` inspects the helper's container status and reports a missing or stopped helper.

On Docker, setup uses the managed `b9r-workspaces` bridge. New Docker developer workspaces use the same bridge, where the proxy is reachable at `http://b9r-proxy-llm:8317`. The bridge keeps ordinary outbound Internet access for APT and inner Docker registry pulls. It does not isolate workspaces from each other or enforce an egress policy. Setup attaches an existing managed proxy without recreating it; it does not migrate existing workspaces. Podman networking is unchanged.

The helper listens on port 8317 inside its container. Setup publishes no host port. To connect a Codex account from Docker, run:

```bash
docker exec -it b9r-proxy-llm /CLIProxyAPI/CLIProxyAPI --config /data/config.yaml --codex-device-login
```

Use `podman exec` with the Podman backend. Run the device login once for this volume. Workspace client authentication and Pi configuration are not provisioned yet.
