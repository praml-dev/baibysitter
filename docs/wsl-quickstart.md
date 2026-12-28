# Debian on WSL quickstart

Use this guide to install Baibysitter on a fresh Debian distribution under WSL.

## 1. Install Debian from Windows

**Warning: `wsl --unregister Debian` permanently deletes the registered `Debian` distribution and all data stored inside it, including an existing Debian 13 installation.** Back up any data you need before resetting it. If you want to keep an existing Debian installation, skip this section and open it with `wsl -d Debian`. If `Debian` is not installed yet, skip the unregister command.

Only if you intend to reset an existing Debian installation, run this in Windows PowerShell:

```powershell
# ⚠️ DESTRUCTIVE: permanently deletes Debian and all data stored inside it.
wsl --unregister Debian
```

For a fresh installation, run this separately in Windows PowerShell:

```powershell
wsl --install Debian
```

On the first launch, follow the prompts to create your Debian user account. If Debian does not open automatically, launch it with `wsl -d Debian` from PowerShell.

## 2. Install Baibysitter inside Debian

Run these commands in the Debian shell as your regular user:

```bash
sudo apt update -y
sudo apt upgrade -y
sudo apt install -y curl git python3-yaml
curl -fsSL https://raw.githubusercontent.com/praml-dev/baibysitter/main/install.sh | bash
"$HOME/.baibysitter/b9r" setup
```

The Python package is for the optional management command in step 5. The bootstrap only downloads the checkout; it does not configure the host or run setup. The next command starts setup explicitly. Review its host plan before approving it. If setup is declined or fails, the checkout remains for retry; do not treat the host as configured. See [host setup](setup.md) for backend options and setup changes.

## 3. Start a new Debian session

After setup completes successfully, leave the Debian shell:

```bash
exit
```

Back in Windows PowerShell, start a new Debian session:

```powershell
wsl -d Debian
```

The new session picks up the PATH change and any new Docker group membership. In Debian, verify the installation:

```bash
b9r diag
```

### Try Pi in a workspace

Fresh Debian and Ubuntu workspaces include the stock Pi CLI and static
`~/.pi/agent/{settings,auth,models}.json` files. Settings declare the `subagent`,
`web_fetch`, and `web_search` extensions and enable CodeMode; the image build installs the
extensions into the new-user skeleton during image build. An interactive Bash
loads the workspace inference key from `/etc/b9r/inference-key` into `B9R_LLM_API_KEY`;
Pi's `auth.json` refers to that variable, while `models.json` points its OpenAI
provider at the local Docker proxy. No proxy is needed just to start Pi:

```bash
b9r create debian-13 as dev-001  # or: b9r create ubuntu-24.04 as dev-001
b9r shell --name dev-001
pi
```

For inference, set up and sign in to the proxy as described below, then open a
new workspace shell and select an OpenAI model available through that proxy in
Pi. The static Pi catalog is not synchronized with the proxy: the model picker
may show models the proxy does not offer, and non-OpenAI model IDs may need
additional Pi configuration. The shell variable is inherited by child processes;
never print or commit it. The key is not embedded in the image or Pi files.
The stock Codex CLI is installed with a static Responses provider for the same
workspace key. The Claude Code CLI is also installed; when the proxy provides a
workspace key, interactive Bash sets `ANTHROPIC_BASE_URL` to
`http://b9r-proxy-llm:8317` and `ANTHROPIC_AUTH_TOKEN` to that key. When the proxy is configured, both CLIs use the workspace key; the image
contains no provider sign-in or credential. Run `codex --version` or
`claude --version` to verify installation, and choose a model available through
the proxy (for example, `codex -m MODEL_ID`). No CLI model is hard-coded. Normal
image-layer caching applies, and existing containers are not upgraded.

## 4. Set up the optional LLM proxy

Host setup removes its temporary test workspace. It does not start the LLM proxy, so seeing no running Baibysitter containers after setup is normal.

```bash
b9r llm-proxy setup
b9r llm-proxy status
```

With standard local Docker, a new proxy defaults to `127.0.0.1:8317`. `setup --publish` chooses a binding for a **new** proxy. For an existing proxy use [`b9r llm-proxy publish ADDRESS:PORT`](setup.md#change-an-existing-docker-binding).

During every explicit proxy setup, Baibysitter asks for a management password without echoing it. A non-empty password enables the dashboard/API or rotates the password; press Enter to disable management. EOF or no controlling terminal also disables it and setup continues. Ctrl-C cancels setup. The choice does not affect inference keys or provider sign-ins.

Codex device sign-in does not require the management dashboard or a published OAuth callback port. Run this inside Debian, then open the URL printed by CLIProxyAPI in your Windows browser and enter the one-time code:

```bash
b9r llm-proxy exec --codex-device-login
```

Wait for CLIProxyAPI to report a successful sign-in; an exit status alone is not enough. Do not share or record the code or terminal output. The provider sign-in is stored in the proxy's data volume.
