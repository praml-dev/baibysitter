# Host setup

Run the installer as your regular user on Linux or WSL. If Git is missing, the installer offers to install it using APT and sudo. On an unattended host, install Git in advance. The bootstrap clones into `~/.baibysitter` or runs the existing fast-forward updater, links `b9r`, and calls setup. If Docker was just installed, start the daemon and arrange Docker access for your account before rerunning setup. Setup leaves account and group membership to the host administrator.

```bash
b9r setup
b9r setup --status
b9r setup --component docker
b9r setup --component podman
b9r setup --component sysbox
b9r setup --component gvisor
```

Setup reports installed packages or executable versions and the package candidates it knows about. With a terminal, setup asks which engine to install or update (Docker, Podman, or skip) and then which runtime (Sysbox, gVisor, or skip). Press Enter to accept the displayed default. Each package change has a separate confirmation. On a fresh checkout, the selected runtime becomes the workspace default only after the smoke test passes. An existing config or environment override keeps its existing runtime. If you choose Podman, setup offers package maintenance and skips workspace configuration. Use `--component` to refresh APT candidates and manage individual components independently of the workspace backend. Every package transaction requires approval, except that prerequisite packages for the gVisor APT source are covered by the prompt to add that source. Package hooks can reload or restart services. Sysbox and gVisor package maintenance stops if the standard local Docker daemon has any containers or cannot be inspected. Schedule vendor maintenance separately in that case. Setup keeps existing containers, preserves APT conffiles, and uses APT's no-removal option. Vendor runtime packages can register a named runtime and fill missing Docker settings. Setup does not select a system-wide default runtime.

Docker uses the host's available `docker.io` package for a new installation or updates the existing `docker-ce` package through its configured source. Podman uses the configured `podman` package. Sysbox CE uses the project's verified v0.7.2 package for amd64 or arm64, checks its release SHA-256, and never downgrades a newer version. gVisor uses the signed `runsc` package from configured APT sources. If automatic registration is unavailable, interactive setup can add the named runtime to the local Docker daemon and reload it with approval, while keeping any existing `runsc` entry. If no candidate is available, setup offers to add the official stable APT source with a dedicated signing key. Software installed outside these packages stays under its original installer. See the [Sysbox v0.7.2 release](https://github.com/nestybox/sysbox/releases/tag/v0.7.2) and the [gVisor installation guide](https://gvisor.dev/docs/user_guide/install/).

| Engine and runtime | Workspace support |
| --- | --- |
| Docker + Sysbox | Default |
| Docker + gVisor | Experimental. Setup requires the actual nested Docker workspace to start successfully with `runsc` on this host. |
| Podman + Sysbox | Unverified and rejected for workspace use |
| Podman + gVisor | Unverified and rejected for workspace use |

Use `B9R_RUNTIME=gvisor b9r setup` to try the experimental backend. The probe builds the bundled image, starts a uniquely named workspace, checks the inner Docker daemon, and removes only its own container. The image may be cached afterward. The probe uses the selected Docker context. Package maintenance affects the local host, so use `--check` when verifying a remote context.

Without a controlling terminal, the bootstrap reports component status and defers interactive setup. Run `b9r setup --check` to validate an already configured backend and save defaults without installing packages. Failed validation or testing leaves existing configuration intact.

A successful check creates the gitignored `~/.baibysitter/config.sh` if it is absent. Setup keeps any existing file byte for byte. Edit the existing file to change saved defaults. Values already set in the environment take precedence, including an explicit empty value. Empty or unsupported values produce a validation error, and an unset value falls back to the file, then the Docker/Sysbox program defaults. The status command is read-only and works even when a backend value is invalid.
