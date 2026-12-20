# Baibysitter repository instructions

This repository is managed by the Praml Dev project registry at `@../project/` (the sibling `../project/` checkout next to the primary Baibysitter checkout). Start with its [index](../project/index.md) and [Baibysitter repository record](../project/repositories/baibysitter.md) for shared tasks, decisions, and verification records. Follow the [registry instructions](../project/AGENTS.md) when working there. Use full-history checkouts and SSH for development Git remotes; `main` is the integration branch.

## Change delivery

- Deliver code changes intended for integration through a pull request against `main`: update the existing PR for the same task, or open a new one. This applies to focused requests such as `/code-gc`, too. Do not routinely ask whether to stop at a local commit.
- Keep work local when explicitly requested or when edits are only temporary diagnostics, not a proposed fix. Read-only investigations do not need a PR.
- Give the verified PR link in the first completion message. If publication is blocked, explain why and state what remains local. Do not merge without explicit authorization.

## Working on `b9r`

- Run `./b9r help` from the repository root; no installation is needed for CLI help. Keep command parsing in executable [`modules/`](modules/) and shared behavior in [`lib/`](lib/). Follow the [module contract](docs/modules.md), including help and `--list` behavior.
- Keep host setup and package maintenance consistent with the approval and backend rules in [host setup](docs/setup.md). Preserve ownership checks and operator data. Do not treat the Bash MVP as a sandbox for untrusted agents.
- When adding files needed by CI, update the explicit source list in the [Bash MVP workflow](.github/workflows/bash-mvp.yml).

## Local checks

Run from the repository root on a Debian or Ubuntu development environment with Bash, Git, jq, GNU coreutils, and util-linux (`flock`, `script`). These checks do not require a live container daemon:

```bash
(
  set -e
  for file in b9r install.sh lib/*.sh lib/engines/*.sh lib/runtimes/*.sh modules/* tests/*.sh proxies/*/*.sh; do
    bash -n "$file"
  done
  for test in tests/{setup,forward,maintenance,diag,install}.sh; do
    bash "$test"
  done
)
```

Run live Docker/Sysbox, Podman, or forwarding smoke tests only in CI or on an explicitly approved disposable host. Host setup can install packages or restart services; live forwarding can publish ports on all interfaces of the selected Docker host.
