# Baibysitter repository instructions

This repository is managed by the Praml Dev project registry at `@../project/` (the sibling `../project/` checkout next to the primary Baibysitter checkout). Start with its [index](../project/index.md) and [Baibysitter repository record](../project/repositories/baibysitter.md) for shared tasks, decisions, and verification records. Follow the [registry instructions](../project/AGENTS.md) when working there. Use full-history checkouts and SSH for development Git remotes; `main` is the integration branch.

## Working on `b9r`

Baibysitter is pre-production. Do not maintain backward compatibility, legacy code paths, or migration logic for previous versions, configurations, or managed resources unless explicitly requested. Prefer a clean implementation and remove obsolete compatibility code. This does not authorize touching unrelated resources or bypassing ownership checks.

Keep the implementation simple: validate supported engines centrally instead of adding Docker-only checks throughout the code. Do not add rollback or recovery machinery unless explicitly requested. Shared proxies are normal project services: `b9r update` may build their images, and proxy containers may be restarted or replaced at any time. Preserve ownership checks and operator data.

- Run `./b9r help` from the repository root; no installation is needed for CLI help. Keep command parsing in executable [`modules/`](modules/) and shared behavior in [`lib/`](lib/). Follow the [module contract](docs/modules.md), including help and `--list` behavior.
- Keep host setup and package maintenance consistent with the approval and backend rules in [host setup](docs/setup.md). Preserve ownership checks and operator data. Do not treat the Bash MVP as a sandbox for untrusted agents.
- Check every host-side tool required by the selected setup path during setup, and install missing supported APT prerequisites through the existing approval flow. After setup succeeds, command modules may assume those prerequisites and should not repeat availability checks. Keep bootstrap checks in `install.sh` for tools needed before setup can run, and keep an optional feature's prerequisite check in that feature's setup entry point.
- When a change fits the shared container filesystem, prefer `images/default-rootfs/` over duplicated changes to both distro Dockerfiles. Keep Dockerfiles for distro-specific package and build steps.
- Put shared configuration that applies only to the finished workspace image in `images/default-image-config/`; copy it after build-time package updates. Service names such as `b9r-proxy-llm` and `b9r-proxy-http` can be hard-coded.
- Put common workspace environment variables in `images/workspace.env`; apply them when creating containers.
- Manage workspaces with Compose. Workspace containers may be recreated during ordinary startup. Runtime choices are `sysbox`, `runc`, and `runsc`; do not add migration paths for former names.
- Manage host TCP forwarding with one Compose project per host port. Forwarders target the stable workspace name on `b9r-workspaces`, so workspace recreation needs no relay retargeting. Keep update and removal logic direct: no staging, rollback, or compatibility handling for older non-Compose relays.
- When adding files needed by CI, update the explicit source list in the [Bash MVP workflow](.github/workflows/bash-mvp.yml).

## Local checks

Run from the repository root on a Debian or Ubuntu development environment with Bash, Git, GNU coreutils, util-linux (`flock`, `script`), and Python 3 with PyYAML for `tests/llm-proxy.sh`. These checks do not require a live container daemon. Install Zsh as well when running the full simulated suite, which includes the native Zsh completion test:

```bash
(
  set -e
  for file in b9r install.sh lib/*.sh lib/engines/*.sh modules/* tests/*.sh proxies/*/*.sh; do
    bash -n "$file"
  done
  for test in tests/{setup,setup-plan,forward,maintenance,diag,install,update-notice,llm-proxy}.sh; do
    bash "$test"
  done
)
```

Run live Docker/Sysbox, Podman, or forwarding smoke tests only in CI or on an explicitly approved disposable host. Host setup can install packages or restart services; live forwarding can publish ports on all interfaces of the selected Docker host.
