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

Install as your regular user on Linux or WSL with Bash, curl, GNU coreutils, and `flock` from util-linux. On an APT-based host the installer offers to install any missing packages from Git and jq.

```bash
curl -fsSL https://raw.githubusercontent.com/praml-dev/baibysitter/main/install.sh | bash
```

The installer clones the full repository to `~/.baibysitter` and links `~/.local/bin/b9r` to its dispatcher. Open a new terminal to load the PATH change for Bash or Zsh, or add `~/.local/bin` to your shell's PATH. The installer runs `b9r setup`. Use `b9r update` to fast-forward the installed branch. Updates refuse local tracked edits or changes that would overwrite untracked files, including `config.sh`.

The default backend is Docker + Sysbox. Setup loads saved defaults, asks for the engine and runtime, offers package maintenance on APT-based hosts, and runs an isolated workspace smoke test before saving local defaults. Your account needs access to the selected Docker daemon. See [host setup](docs/setup.md) for unattended operation, package sources, and the backend matrix. Ordinary developer workspaces use the engine's default networking and add no b9r CPU limits.

```bash
b9r diag
b9r create debian-13 as dev-001
b9r list
b9r shell --name dev-001
b9r run --name dev-001 -- uname -a
b9r run --name dev-001 -- docker run --rm debian:13 cat /etc/debian_version
b9r run help
b9r update help
b9r rm --name dev-001
```

`b9r diag` reports the selected engine and runtime and tests Debian 13 startup, Docker-in-Docker, and a second nested Docker daemon. Checks use a temporary workspace. The nested checks run local images without external container networking and skip the `builtin` runtime. A failed check exits with status 1.

With the default backend, the outer container runs with Sysbox and has its own inner Docker daemon. The host Docker socket stays on the host. Commands default to root inside the workspace. `b9r shell` opens interactive Bash in a running workspace. Use `--as USER` to choose a container user and type `exit` to leave the shell. Removing a workspace deletes its container and local changes.

Commands live in [`modules/`](modules/) and follow the [module contract](docs/modules.md). The MVP Dockerfile lives in `images/debian-13/`. A future `playpens/` directory will hold Dockerfiles and per-environment limit settings once their configuration format is agreed.

## Offline workers (opt-in)

`b9r create worker` uses an existing local image with Docker + gVisor. This separate profile is for supervised offline tasks with staged inputs and read-only skills; it does not change ordinary developer workspaces. See [offline workers](docs/offline-workers.md) for staging rules, limits and cleanup.

## License

[Apache License 2.0](LICENSE).
