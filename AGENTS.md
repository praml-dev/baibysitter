# Baibysitter repository instructions

This repository is managed by the Praml Dev project registry at `@../project/` (the sibling `../project/` checkout next to the primary Baibysitter checkout). Start with its [index](../project/index.md) and [Baibysitter repository record](../project/repositories/baibysitter.md) for shared tasks, decisions, and verification records. Follow the [registry instructions](../project/AGENTS.md) when working there. Use full-history checkouts and SSH for development Git remotes; `main` is the integration branch.

## Working on `b9r`

Baibysitter is pre-production. Do not maintain backward compatibility, legacy code paths, or migration logic for previous versions, configurations, or managed resources unless explicitly requested. Prefer a clean implementation and remove obsolete compatibility code. This does not authorize touching unrelated resources or bypassing ownership checks.

Keep the implementation simple: validate supported engines centrally instead of adding Docker-only checks throughout the code. Do not add rollback or recovery machinery unless explicitly requested. Shared proxies are normal project services: `b9r update` may build their images, and proxy containers may be restarted or replaced at any time. Preserve ownership checks and operator data.

- Run `./b9r help` from the repository root; no installation is needed for CLI help. Keep command parsing in executable [`modules/`](modules/) and shared behavior in [`lib/`](lib/). Follow the [module contract](docs/modules.md), including help and `--list` behavior.
- Put feature-specific lifecycle behavior in phase directories: `hooks/setup-pre-probe/`, `hooks/setup/`, `hooks/update/`, and `hooks/workspace/{pre-up,post-up,pre-down,post-down}/`. Use the shared `lib/hooks.sh` runner and keep dispatchers generic. For image hooks use `/etc/b9r/image.d/{bootstrap,update}/`. Use relative symlinks to shared executable implementations outside the scanned phase directories when appropriate; do not invoke unrelated phase hooks just to skip them in each script. Follow the [hook contract](hooks/README.md).
- Keep host setup and package maintenance consistent with the approval and backend rules in [host setup](docs/setup.md). Preserve ownership checks and operator data. Do not treat the Bash MVP as a sandbox for untrusted agents.
- Assume standard Debian/Ubuntu system utilities (including Bash, coreutils, grep, sed, awk and flock) are available; do not probe or install individual basic utilities. Declare additional required host packages, including optional-service dependencies, in the central `setup_host_packages` list. Interactive `b9r setup` installs missing packages through APT with the existing approval flow and without requesting upgrades of installed packages. After setup, commands may assume those dependencies and must not repeat availability checks or install prerequisites themselves. Check Git in the bootstrap and APT/sudo access in setup; keep backend-specific version and function checks.
- When a change fits the shared container filesystem, prefer `images/default-rootfs/` over duplicated changes to both distro Dockerfiles. Keep Dockerfiles for distro-specific package and build steps.
- Keep build-time files shared across distributions in `images/default-rootfs/`. Pass workspace runtime settings, including the APT proxy URL, through `images/workspace-compose.yaml` and create runtime files from the container entrypoint. Do not copy runtime network configuration into the image build.
- Put common workspace environment variables in `images/workspace.env`; apply them when creating containers.
- Manage workspaces with Compose. Workspace containers may be recreated during ordinary startup. Runtime choices are `sysbox`, `runc`, and `runsc`; do not add migration paths for former names.
- Manage host TCP forwarding with one Compose project per host port. Forwarders target the stable workspace name on `b9r-workspaces`, so workspace recreation needs no relay retargeting. Keep update and removal logic direct: no staging, rollback, or compatibility handling for older non-Compose relays.
- When adding files needed by CI, update the explicit source list in the [Bash MVP workflow](.github/workflows/bash-mvp.yml).

## Local checks

Run from the repository root on a Debian or Ubuntu development environment with Bash, Git, GNU coreutils, util-linux (`flock`, `script`), and Python 3 with PyYAML for `tests/llm-proxy.sh`. These checks do not require a live container daemon. Install Zsh as well when running the full simulated suite, which includes the native Zsh completion test:

```bash
(
  set -e
  shopt -s nullglob
  for file in b9r install.sh lib/*.sh lib/engines/*.sh modules/* hooks/setup/* hooks/update/* hooks/workspace/*/* images/default-rootfs/usr/local/bin/b9r-image images/default-rootfs/etc/b9r/image.d/*/* tests/*.sh proxies/*/*.sh; do
    bash -n "$file"
  done
  for test in tests/{setup,setup-plan,update,forward,maintenance,diag,install,update-notice,llm-proxy,images,workspace-rebuild,image-refresh}.sh; do
    bash "$test"
  done
)
```

Run live Docker/Sysbox, Podman, or forwarding smoke tests only in CI or on an explicitly approved disposable host. Host setup can install packages or restart services; live forwarding can publish ports on all interfaces of the selected Docker host.
