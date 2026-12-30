# Debian on WSL quickstart

## 1. Open Debian

Use WSL 2. In Windows PowerShell, install Debian if you don't already have it:

```powershell
wsl --install -d Debian
```

Create your Debian user when prompted. If Debian is already installed or does not open automatically, run `wsl -d Debian` in PowerShell.

## 2. Install Baibysitter

In the Debian shell, as your regular user:

```bash
sudo apt update
sudo apt install -y curl git
curl -fsSL https://raw.githubusercontent.com/praml-dev/baibysitter/main/install.sh | bash
"$HOME/.baibysitter/b9r" setup
```

The bootstrap downloads the checkout. Review the [setup plan](setup.md), keep Sysbox if you want Docker-in-Docker, and approve it to install the remaining packages and start the LLM proxy. Press Enter at the initial management password prompt if you don't need the dashboard.

When setup finishes, type `exit` in Debian. Back in PowerShell, reopen Debian to pick up PATH and Docker group changes:

```powershell
wsl -d Debian
```

Run `b9r diag` inside Debian to check the installation.

## 3. Sign in to the LLM proxy

Workspaces have no direct internet access. AI agents reach their models through the [LLM proxy](setup.md#llm-proxy) started during setup. Sign in to a provider before trying an agent. For Codex, run this in Debian:

```bash
b9r llm-proxy exec -- --codex-device-login
```

Open the URL it prints in your Windows browser, enter the one-time code, and wait for confirmation in the terminal. Don't share the code. Your provider credentials stay in the proxy, not the workspace.

For browser sign-in, use `b9r llm-proxy login codex` or `b9r llm-proxy login claude`. Baibysitter opens the [callback port](setup.md#browser-login) only while login runs.

If proxy setup failed, use `b9r llm-proxy setup` to retry and `b9r llm-proxy status` to check it. See [provider sign-ins](setup.md#run-upstream-cliproxyapi-commands) for Claude and other options.

### Try Pi in a workspace

```bash
b9r create debian-13 as dev-001
b9r shell
```

Inside the workspace, run `pi`, `codex`, or `claude` and pick a model available through your proxy. Pi's built-in list can include models your proxy does not offer. See [workspace inference keys](setup.md#workspace-inference-keys-on-standard-local-docker) for details.

## Reset an existing Debian distro

This is **not** needed to install Baibysitter. If you want to start over, back up your files first: **`wsl --unregister Debian` permanently deletes the registered Debian distro and all its data.**

Only to deliberately reset Debian, run in PowerShell:

```powershell
wsl --unregister Debian
```

Then follow step 1 to install it again.
