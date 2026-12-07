# baibysitter

<img src="assets/baibysitter.svg" alt="baibysitter wordmark with green ai lettering and a safety gate icon" width="410">

**Childproof your infrastructure.**

*Don't let your AI put SSH keys in its mouth.*

baibysitter is a project for running untrusted AI coding agents in isolated development environments. The goal is to give an agent room to edit code and run tests while limiting which files, credentials, networks, and host resources it can reach.

## Project status

The Bash MVP creates Debian 13 workspaces with an inner Docker daemon on a host running Docker and Sysbox. It is intended for development and compatibility testing. Support for untrusted agents depends on the planned safeguards below.

## Planned safeguards

- **Isolated workspaces.** Run each agent session in a disposable environment. Expose a dedicated working copy and explicitly approved files so the agent can work without broad access to the host filesystem.
- **Network restrictions.** Deny outbound network access by default. Allow approved destinations for tasks that need network access, such as fetching dependencies, while keeping private networks and host services out of reach.
- **Credential protection.** Keep host SSH keys, SSH agent sockets, cloud credentials, and inherited secrets outside the workspace by default. For tasks that need authenticated access, the plan is to grant narrowly scoped, short-lived credentials explicitly.
- **Resource limits.** Bound CPU, memory, disk usage, process count, and session duration to limit how much a single run can consume.
- **Runtime adapters.** Use a common policy model across container and VM backends. Each adapter would declare which safeguards it can enforce. If the selected backend cannot enforce a required safeguard, the environment should refuse to start.

## The `b9r` CLI

Install as your regular user on Linux or WSL with Git, Bash, curl, GNU coreutils, and `flock` from util-linux.

```bash
curl -fsSL https://raw.githubusercontent.com/praml-dev/baibysitter/main/install.sh | bash
```

The installer clones the full repository to `~/.baibysitter` and links `~/.local/bin/b9r` to its dispatcher. Open a new terminal to load the PATH change for Bash or Zsh, or add `~/.local/bin` to your shell's PATH. Use `b9r update` to fast-forward the installed branch. Updates preserve local tracked edits and untracked files by refusing changes that would overwrite them.

Docker and Sysbox must already be configured on the execution host. Your account needs access to its Docker daemon. The MVP uses Docker's default networking and adds no b9r CPU limits.

```bash
b9r create debian-13 as dev-001
b9r list
b9r run --name dev-001 -- uname -a
b9r run --name dev-001 -- docker run --rm debian:13 cat /etc/debian_version
b9r run help
b9r update help
b9r rm --name dev-001
```

The outer container runs with Sysbox and has its own inner Docker daemon. The host Docker socket stays on the host. Commands default to root inside the workspace. Removing a workspace deletes its container and local changes.

Commands live in [`modules/`](modules/) and follow the [module contract](docs/modules.md). The MVP Dockerfile lives in `images/debian-13/`. A future `playpens/` directory will hold Dockerfiles and per-environment limit settings once their configuration format is agreed.

## License

[Apache License 2.0](LICENSE).
