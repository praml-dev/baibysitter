# Debian on WSL quickstart

Use this guide to install Baibysitter on a fresh Debian distribution under WSL.

## 1. Install Debian from Windows

**Warning: `wsl --unregister Debian` permanently deletes the registered `Debian` distribution and all data stored inside it, including an existing Debian 13 installation.** Back up any data you need before resetting it. If you want to keep an existing Debian installation, skip this section and open it with `wsl -d Debian`. If `Debian` is not installed yet, skip the unregister command.

Run the applicable commands in Windows PowerShell, not inside Debian:

```powershell
wsl --unregister Debian
wsl --install Debian
```

On the first launch, follow the prompts to create your Debian user account. If Debian does not open automatically, launch it with `wsl -d Debian` from PowerShell.

## 2. Install Baibysitter inside Debian

Run these commands in the Debian shell as your regular user:

```bash
sudo apt update -y
sudo apt upgrade -y
sudo apt install curl -y
curl -fsSL https://raw.githubusercontent.com/praml-dev/baibysitter/main/install.sh | bash
```

Review the install plan before approving it. See [host setup](setup.md) for backend options and what the installer changes.

## 3. Start a new Debian session

After installation completes, leave the Debian shell:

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
