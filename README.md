# baibysitter

<img src="assets/baibysitter.svg" alt="baibysitter wordmark with green ai lettering and a safety gate icon" width="410">

**Childproof your infrastructure.**

*Don't let your AI put SSH keys in its mouth.*

Run Pi, Codex, or Claude Code in a disposable Docker workspace. The default Debian 13 workspace can run its own Docker daemon with Sysbox; the host Docker socket stays outside.

Baibysitter is pre-production. Use it for development and testing, not as a security sandbox for untrusted agents. Updates may require recreating managed resources.

## Quick start

On Debian or Ubuntu, run as your regular user. On Windows, start with the [Debian on WSL quickstart](docs/wsl-quickstart.md).

```bash
sudo apt update
sudo apt install -y curl git
curl -fsSL https://raw.githubusercontent.com/praml-dev/baibysitter/main/install.sh | bash
"$HOME/.baibysitter/b9r" setup
```

The bootstrap downloads the checkout. Setup installs the remaining host packages after you approve its plan and starts the LLM proxy. Choose the default **Sysbox** if you want Docker inside your workspaces. When setup finishes, open a fresh login session for PATH and any new Docker group membership.

Workspaces have no direct internet access. **AI agents need the LLM proxy and a provider sign-in.** For example, sign in to Codex by following the device prompt:

```bash
b9r llm-proxy exec -- --codex-device-login
```

Create a workspace and open a shell:

```bash
b9r create debian-13 as dev-001
b9r shell
```

Use a new name: creating a Compose-managed workspace again with the same name replaces its container and deletes its local files.

Inside, run `codex` or `pi` and choose a model available through the proxy. The bundled Ubuntu 24.04 image is also available (`ubuntu-24.04`).

**Handy commands:** `b9r list` shows workspaces, `b9r diag` checks your setup, and `b9r update` updates Baibysitter without replacing workspaces. Type `b9r ` then Tab in Bash or Zsh to explore.

## Milestones

- ✅ **Easy installation.** A checkout-only bootstrap followed by one [host setup plan](docs/setup.md).
- ✅ **Disposable workspaces.** Separate workspace filesystems; host directories and credentials are not copied into new workspaces.
- ✅ **Docker-in-Docker.** Sysbox runs a workspace-owned Docker daemon without sharing the host socket; nested Docker on `runc` is best effort.
- ✅ **Bash and Zsh tab completion.** Complete commands, image IDs, workspace names, and [supported arguments](docs/modules.md#shell-completion).
- ✅ **Host → workspace TCP forwarding.** `b9r forward` publishes on all IPv4 interfaces of the selected Docker host.
- ✅ **Keep LLM provider credentials out of workspaces.** Provider sign-ins stay with [the proxy](docs/setup.md#workspace-inference-keys-on-standard-local-docker); each eligible workspace receives its own revocable inference key.
- 🚧 **Workspace network isolation.** Docker workspaces have no direct internet access. They share an [internal bridge](docs/setup.md#docker-network-layout) and can reach each other and the proxies on it.
- ✅ **Proxy-mediated HTTP(S) access.** Workspaces can reach HTTP and HTTPS destinations through a [managed proxy with an editable destination allowlist](docs/setup.md#http-proxy-for-workspaces).
- 🚧 **Git over SSH.** The [default OpenSSH relay](proxies/git-ssh/README.md) keeps host SSH keys out of workspaces. Repository access is governed by the upstream server; trusted workspaces only until push filtering is implemented. Set `B9R_GIT_SSH_DIR=none` to disable it.
- 📋 **Scoped host access.** Dedicated working copies, explicitly allowed files, and narrowly scoped credentials for tasks that need them.
- 📋 **Workspace → host port forwarding.** Explicit access to selected host services.
- ⏸️ **Additional backends.** [Engine and runtime adapters](docs/modules.md#engine-and-runtime-adapters) are in place. Docker is the supported engine; Podman and work on additional backends are paused.

## More details

[Host setup and networking](docs/setup.md) · [WSL quickstart](docs/wsl-quickstart.md) · [CLI reference](docs/modules.md) · [Workspace images](images/README.md) · [Uninstall manually](docs/setup.md#uninstall-manually)

## License

[Apache License 2.0](LICENSE).
