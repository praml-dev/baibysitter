# Host setup

Run the installer as your regular user on Linux or WSL. If Git is missing, the installer offers to install it using APT and sudo. On an unattended host, install Git in advance. The bootstrap clones into `~/.baibysitter` or runs the existing fast-forward updater, links `b9r`, and calls setup. Setup checks access after engine installation. For the standard local Docker socket, it offers to add your account to the `docker` group when needed. This grants root-level access and requires an explicit yes. Setup uses the group for its own smoke test after checking it with `sg`. Run `newgrp docker` or sign out and back in to enable Docker in your existing shell. `b9r setup --check` only verifies access and never changes group membership. [Docker's post-install guide](https://docs.docker.com/engine/install/linux-postinstall/)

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

Docker uses the host's available `docker.io` package for a new installation or updates the existing `docker-ce` package through its configured source. Podman uses the configured `podman` package. Sysbox CE uses the project's verified v0.7.2 package for amd64 or arm64, checks its release SHA-256, and never downgrades a newer version. gVisor uses the signed `runsc` package from configured APT sources. If automatic registration is unavailable, interactive setup can add the named runtime to the local Docker daemon and reload it with approval, while keeping any existing `runsc` entry. If APT has no candidate or offers a Debian build older than `0.0~20261026.0-1`, setup offers the official stable APT source with a dedicated signing key. Debian's older `runsc` can reject startup with `cannot run with network enabled in root network namespace`, even with Docker's `--network=none`. Use `b9r setup --component gvisor` to update an affected installation, then check a plain `runsc` container before running the nested Docker smoke test. [Debian bug #1102747](https://bugs.debian.org/cgi-bin/bugreport.cgi?bug=1102747) Software installed outside these packages stays under its original installer. See the [Sysbox v0.7.2 release](https://github.com/nestybox/sysbox/releases/tag/v0.7.2) and the [gVisor installation guide](https://gvisor.dev/docs/user_guide/install/).

| Engine and runtime | Workspace support |
| --- | --- |
| Docker + Sysbox | Default |
| Docker + gVisor | Experimental. Setup requires the actual nested Docker workspace to start successfully with `runsc` on this host. |
| Docker + builtin | Debian workspace with Docker's default runtime |
| Podman + builtin | Debian workspace with Podman's default runtime |

Choose `podman` and `builtin` for a plain Debian workspace. With `builtin`, you can create, list, enter, and remove workspaces, but the workspace contains no inner Docker daemon. Sysbox and experimental gVisor use the separate Docker-in-Docker image. The smoke probe creates a uniquely named workspace, checks that a command runs (or that the inner Docker daemon starts), and removes its own container. Switching engines leaves existing workspaces in their original engine. Use both environment overrides to work with a previous backend, for example `B9R_ENGINE=docker B9R_RUNTIME=sysbox b9r list`.

Without a controlling terminal, the bootstrap reports component status and defers interactive setup. Run `b9r setup --check` to validate an already configured backend and save defaults without installing packages. Failed validation or testing leaves existing configuration intact.

A successful smoke test creates the gitignored `~/.baibysitter/config.sh` if it is absent. If you choose a different backend interactively, setup asks before replacing a file it generated. Edit a custom config file directly to change its saved defaults. Environment overrides take precedence, including explicit empty values, and leave existing saved defaults intact. An empty or unsupported value results in a validation error. Use `--status` for a read-only component inventory.
