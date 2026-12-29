# Host lifecycle hooks

Setup and update use the shared [hook runner](../lib/hooks.sh). The caller
provides the phase, environment and optional execution prefix.

## Setup hooks

Interactive `b9r setup` runs the executable entries in `hooks/setup/` after
installing the common host packages, verifying the workspace backend, saving
the configuration and installing the command link. `setup --check`, `--status`
and `--component` do not run setup hooks.

The setup module executes each entry in filename order with no arguments, in
its own process with `B9R_ROOT`, `B9R_ENGINE` and `B9R_RUNTIME` exported. It uses
the same Docker group access as the workspace smoke test, if group membership
was just established. The setup lock stays with the caller; hooks receive no
lock descriptor. Hooks can use the controlling terminal for feature-specific
configuration. A failing hook stops the sequence and fails setup; rerun
`b9r setup` after correcting the cause. Already completed steps are retained.

| Hook | What it does |
| --- | --- |
| `10-llm-proxy` | Runs `b9r llm-proxy setup` through its module, including management password handling and provider/model discovery. |

Add trusted executable scripts directly to `hooks/setup/` for new
feature-specific setup behavior. The same ordering, process isolation and
retry requirements apply as for update hooks below. Do not place documentation
or non-executable files inside either scanned directory.

## Update hooks

The `update/` subdirectory contains hooks that `b9r update` runs after it
fast-forwards the current Baibysitter checkout. Hooks keep feature-specific
maintenance out of the [`b9r` command dispatcher](../b9r).

For the complete update and rebuild behavior, see
[`docs/modules.md#updating`](../docs/modules.md#updating).

### When update hooks run

The `b9r` launcher sets and exports `B9R_ROOT` to the absolute checkout path
before it invokes modules or hooks. They use this variable to find files in
the checkout and are not intended to run standalone. After a successful
fast-forward, `b9r update` loads and validates `config.sh` once and exports
`B9R_ENGINE` and `B9R_RUNTIME` before it starts the hooks.

Run the installed checkout's update command:

```bash
b9r update
```

The command verifies that the checkout uses the official Baibysitter remote,
takes the update lock, fetches the current branch, and fast-forwards it. It
refuses tracked local changes and divergent history. Only after the
fast-forward succeeds does it execute the entries directly inside
`update/`.

Hooks run in shell glob order, which is filename order. Numeric prefixes make
the intended sequence explicit. The dispatcher invokes each entry directly,
with no arguments, and closes its update-lock file descriptor before starting
the hook. It does not filter by file type or executable bit. Hooks run as the
user who invoked `b9r update`. Each hook starts in its own process, so it
does not inherit Bash functions loaded by the dispatcher. A hook must source
any library whose functions it needs.

A hook failure stops the sequence and makes `b9r update` fail. The Git
fast-forward and any earlier hook effects are already in place; they are not
rolled back. Fix the cause and run `b9r update` again. Hooks should therefore
be safe to retry.

The dispatcher also considers locally installed entries in `update/`,
including untracked files. Every entry is executed as your user, so keep only
executable scripts you trust there. A non-executable entry or a directory is
not skipped; it fails when the dispatcher tries to execute it. Keep
documentation such as this file in `hooks/`, outside the scanned `update/`
directory.

### Shipped update hooks

| Hook | What it does |
| --- | --- |
| `10-llm-proxy` | Delegates with the configured engine to [the CLIProxyAPI lifecycle script](../proxies/cliproxyapi/proxy.sh) in update mode. That script updates an existing eligible managed proxy while preserving its data volume. It skips an absent or stopped proxy and decides whether the selected Docker endpoint can be updated automatically. |
| `15-http-proxy` | Delegates to [the Squid lifecycle script](../proxies/squid/proxy.sh). It validates the Compose configuration and builds the configured Squid image with a base-image pull. It does not start the service. |
| `30-forwarding` | On Docker only, checks existing managed forwarding records, pulls the configured Socat image, and reconciles their relay containers while preserving each rule and its running or stopped state. It skips other engines, a missing Docker CLI, and an empty rule inventory. Invalid or unsafe-to-retarget records are reported. |
| `90-rebuild-suggestion` | Lists workspaces that have a recorded image recipe and prints a `b9r rebuild NAME...` command. It does not rebuild them. An unavailable engine or no eligible workspaces produces no suggestion and does not fail the update. |

The order matters: proxy and relay maintenance runs before the optional
workspace rebuild suggestion. `b9r update` itself does not recreate
workspaces. Review the suggested names, back up anything you need, and run
`b9r rebuild NAME...` yourself if you want to replace those workspaces.
Rebuilding deletes their local files and installed state.

### Adding an update hook

Add an executable file directly under `hooks/update/`. Use a filename prefix
when the hook must run before or after another hook. The dispatcher does not
search subdirectories.

For example:

```bash
#!/usr/bin/env bash
set -euo pipefail

# B9R_ENGINE and B9R_RUNTIME are already exported by b9r update.
# Source a library from "$B9R_ROOT" if this hook needs its functions.
```

Use `$B9R_ROOT` for repository paths. The dispatcher provides it before
invoking the hook, regardless of the current working directory. Keep the operation safe to
retry: a later hook can fail after this one has already completed, and the next
`b9r update` run starts the hook sequence again.

Hook changes are part of the checkout fetched by `b9r update`; new hooks in
the updated revision run during that same update. Do not put unrelated
long-running or interactive setup here.
