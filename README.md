# baibysitter

<img src="assets/baibysitter.svg" alt="baibysitter wordmark with green ai lettering and a safety gate icon" width="410">

**Childproof your infrastructure.**

*Don't let your AI put SSH keys in its mouth.*

baibysitter is a project for running untrusted AI coding agents in isolated development environments. The goal is to give an agent room to edit code and run tests while limiting which files, credentials, networks, and host resources it can reach.

## Project status

The MVP creates Debian 13 development environments with an inner Docker daemon on a host running Docker and Sysbox. It is intended for development and compatibility testing. Support for untrusted agents depends on the planned safeguards below.

## Planned safeguards

- **Isolated workspaces.** Run each agent session in a disposable environment. Expose a dedicated working copy and explicitly approved files so the agent can work without broad access to the host filesystem.
- **Network restrictions.** Deny outbound network access by default. Allow approved destinations for tasks that need network access, such as fetching dependencies, while keeping private networks and host services out of reach.
- **Credential protection.** Keep host SSH keys, SSH agent sockets, cloud credentials, and inherited secrets outside the workspace by default. For tasks that need authenticated access, the plan is to grant narrowly scoped, short-lived credentials explicitly.
- **Resource limits.** Bound CPU, memory, disk usage, process count, and session duration to limit how much a single run can consume.
- **Runtime adapters.** Use a common policy model across container and VM backends. Each adapter would declare which safeguards it can enforce. If the selected backend cannot enforce a required safeguard, the environment should refuse to start.

## The `b9r` CLI

### Install on Linux or WSL

Run this as your regular user after the first GitHub release is published. The installer uses Bash, curl, GNU coreutils, and `flock` from util-linux. It downloads the Linux `amd64` or `arm64` binary and verifies its SHA-256 checksum. Go is required only to build from source.

```bash
curl -fsSL https://raw.githubusercontent.com/praml-dev/baibysitter/main/install.sh | bash
```

The installer puts `b9r` in `~/.local/bin`. When that directory is missing from `PATH`, it adds it to the startup file for Bash or Zsh. Open a new terminal to load the change, or run `export PATH="$HOME/.local/bin:$PATH"` in your current Bash-compatible shell. With other shells, add the directory using that shell's PATH configuration.

```bash
b9r --version
b9r update
```

An interactive `b9r` invocation checks for changes at most once per UTC day and asks before installing one. Set `B9R_UPDATE_MODE=auto` to apply those updates automatically, or `B9R_UPDATE_MODE=disabled` to skip automatic checks. `b9r update` remains available in every mode. Installation and updates use the latest published GitHub release. An invalid or incomplete download leaves the existing executable in place.

### Run the Debian 13 MVP

The Docker host must already have Docker Engine and Sysbox installed, with `sysbox-runc` registered. The user running `b9r` needs access to that Docker daemon. On WSL, Docker and Sysbox must run together on a compatible Linux Docker host.

```bash
b9r create debian:13 --name dev-001
b9r run --name dev-001 -- uname -a
b9r run --name dev-001 -- docker info
b9r run --name dev-001 -- docker run --rm debian:13 cat /etc/debian_version
b9r rm --name dev-001
```

`create` builds the image from the bundled Dockerfile and waits for its inner Docker daemon. Sysbox runs the outer container without Docker's `--privileged` flag. The inner daemon listens on a Unix socket inside the environment. The host Docker socket stays on the host. Commands default to root inside the environment and `--as` selects a different container user. Use `--tty` for interactive terminals. Removing an environment deletes its container and its local changes.

The MVP uses Docker's network defaults and adds no b9r CPU limits. The Dockerfile is under `images/debian-13/`. A future `playpens/` directory will hold Dockerfiles and per-environment limit settings once their configuration format is agreed.

### Build and release

Run `go run . --help` to try the CLI from a source checkout. GitHub Actions builds Linux `amd64` and `arm64` executables and tests the installer and the Sysbox workflow on Linux `amd64`. A tag such as `v0.1.0` publishes the tested binaries and checksum files to GitHub Releases after the checks pass.

## License

[Apache License 2.0](LICENSE).
