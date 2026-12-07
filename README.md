# baibysitter

<img src="assets/baibysitter.svg" alt="baibysitter wordmark with green ai lettering and a safety gate icon" width="410">

**Childproof your infrastructure.**

*Don't let your AI put SSH keys in its mouth.*

baibysitter is a project for running untrusted AI coding agents in isolated development environments. The goal is to give an agent room to edit code and run tests while limiting which files, credentials, networks, and host resources it can reach.

## Project status

The first `b9r` CLI supports user-local installation and updates. Agent execution, runtime adapters, and the safeguards described below are planned.

## Planned safeguards

- **Isolated workspaces.** Run each agent session in a disposable environment. Expose a dedicated working copy and explicitly approved files so the agent can work without broad access to the host filesystem.
- **Network restrictions.** Deny outbound network access by default. Allow approved destinations for tasks that need network access, such as fetching dependencies, while keeping private networks and host services out of reach.
- **Credential protection.** Keep host SSH keys, SSH agent sockets, cloud credentials, and inherited secrets outside the workspace by default. For tasks that need authenticated access, the plan is to grant narrowly scoped, short-lived credentials explicitly.
- **Resource limits.** Bound CPU, memory, disk usage, process count, and session duration to limit how much a single run can consume.
- **Runtime adapters.** Use a common policy model across container and VM backends. Each adapter would declare which safeguards it can enforce. If the selected backend cannot enforce a required safeguard, the environment should refuse to start.

## The `b9r` CLI

### Install on Linux or WSL

Run this as your regular user. The installer uses Bash, curl, GNU coreutils, and `flock` from util-linux.

```bash
curl -fsSL https://raw.githubusercontent.com/praml-dev/baibysitter/main/install.sh | bash
```

The installer puts `b9r` in `~/.local/bin`. When that directory is missing from `PATH`, it adds it to the startup file for Bash or Zsh. Open a new terminal to load the change, or run `export PATH="$HOME/.local/bin:$PATH"` in your current Bash-compatible shell. With other shells, add the directory using that shell's PATH configuration.

```bash
b9r --version
b9r update
```

An interactive `b9r` invocation checks for changes at most once per UTC day and asks before installing one. Set `B9R_UPDATE_MODE=auto` to apply those updates automatically, or `B9R_UPDATE_MODE=disabled` to skip automatic checks. `b9r update` remains available in every mode. This development build installs and updates from the repository's `main` branch. A failed download leaves the existing executable in place.

### Runtime direction

The CLI will run on the machine that manages agent environments. Docker and the container runtime belong on the execution host, which may be a separate Linux VM. The installer requires no runtime and leaves runtime provisioning to a separate setup step.

Sysbox is the first adapter candidate based on the separate Docker-in-Docker experiments. A dedicated VM remains an option for an additional isolation boundary. The planned CLI will create an environment, run an agent inside it, and tear it down. Users will be able to review the resulting changes before bringing them back into their working tree.

## License

[Apache License 2.0](LICENSE).
