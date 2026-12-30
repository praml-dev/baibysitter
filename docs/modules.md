# b9r module contract

A module is an executable file named after its command in `modules/`. Use lowercase letters, digits and hyphens, beginning with a letter. Keep shared code under `lib/`. The reserved names are `list`, `help`, and `update`.

| Invocation | Contract |
| --- | --- |
| `b9r NAME ARG…` | Execute `modules/NAME` with the original arguments, working directory, environment, standard streams, and exit status. |
| `b9r NAME help` | Execute `modules/NAME --help` when `help` is the only module argument. `--help` and `-h` are equivalent. Print usage to stdout and exit zero. Help should work without runtime dependencies. |
| `b9r --commands` | Write the built-in command names and available module names to stdout, one per line, without running any module. Used for shell completion. |
| `b9r list` | Call every module with `--list`, in name order, with stdin connected to `/dev/null`. Write one item per line to stdout. Exit zero with empty output if the module owns no listable items. Diagnostics go to stderr. b9r continues after module failures and exits nonzero if any module failed. |

## Setting up

Interactive `b9r setup` installs the host prerequisites and verifies the selected backend before executing `hooks/setup/` in filename order. Put feature-specific setup in these executable hooks. The setup and update dispatchers share [`lib/hooks.sh`](../lib/hooks.sh); see the [hook contract](../hooks/README.md) for execution, ordering and failure behavior. `setup --check`, `--status` and `--component` do not execute setup hooks.

## Updating

`b9r update` fast-forwards the current branch from the official repository, then executes each entry directly under `hooks/update/` in shell glob order. This includes untracked user-installed hooks. Every entry is executed as your user, so keep only trusted executable hook scripts there; a non-executable file or directory causes the update to stop. Store documentation in [`hooks/README.md`](../hooks/README.md), outside the scanned directory. The dispatcher retains the update lock but does not pass its file descriptor to a hook. Git and already-completed updates are not rolled back. Retry with `b9r update` after correcting the cause. The launcher sets and exports `B9R_ROOT`, the absolute checkout path, for modules and hooks. These scripts rely on the launcher and do not run standalone.

The shipped hooks update the LLM proxy, rebuild the Squid image, and reconcile forwarding relays, then print a `b9r rebuild NAME...` command when managed workspaces with recorded images exist on the selected engine. Stopped workspaces are included; probes without a recipe are not. An unavailable engine does not make the suggestion hook fail. `b9r update` itself never recreates workspaces. To add update behavior for a feature, put an executable directly under `hooks/update/` rather than adding a branch to `b9r`. Use a filename prefix when ordering matters.

Interactive installations check the current branch for updates in the background at most once per 24 hours. If a fast-forward is available, a later command shows the latest commit subjects on stderr. Nothing is installed automatically. Help, list, explicit updates, and invocations without terminal stdin, stdout, or stderr skip the check. Set `B9R_NO_UPDATE_CHECK=1` to disable both checks and notices. State lives under `${XDG_CACHE_HOME:-$HOME/.cache}/baibysitter/update-notice`.

### Rebuild workspaces

Run `b9r rebuild NAME [NAME ...]` with the workspaces you want to replace. It validates every selection and displays the selected engine, runtime and image recipes before asking once for the whole batch. Verify the engine connection before approving. Enter defaults to keeping all workspaces. Without an interactive terminal, nothing is rebuilt. A workspace without a recorded catalog image cannot be rebuilt by this command.

Each selected recipe is built once, with a fresh base-image pull and a new update-layer cache key, before any old workspace is removed. Unchanged installation layers remain reusable. The bundled recipes run `b9r-image update` to refresh APT metadata, upgrade packages without removing them, update Pi and its skeleton extensions, and update Codex. Ordinary builds of these recipes refresh once per UTC day; a rebuild refreshes immediately even on the same day. The `25-node` hook installs the newest Node 24 release using the pinned NVM release and refreshes it during the update stage. When Node changes, NVM reinstalls the global npm packages into the new version before switching `/opt/nvm/current`; the old version and download cache are then removed. The root-owned stable `bin` path is available to noninteractive commands and login shells alike. NVM itself can be sourced from `/opt/nvm/nvm.sh` for inspection; it is not installed per user. The root-only `b9r-image` command remains in the image but is never run implicitly on container start or by `b9r update`. If an image build fails, all selected workspaces remain intact. Replacement uses the same workspace name and the selected engine/runtime. **Local files, installed software and nested containers are not carried over.** TCP connections are interrupted, while Compose-managed forwarding services stay in place and resolve the recreated workspace by its stable container name on the shared network. The normal remove/create path runs the workspace lifecycle hooks, including revocation of the old inference key and issuance of a new one where applicable. See the [hook contract](../hooks/README.md#workspace-hooks). If replacement fails after deletion, there is no rollback; use `b9r create IMAGE as NAME` if the workspace is gone. Export or back up anything you want to keep before accepting.

Workspace creation/removal, forwarding changes and local proxy setup/update use a shared lock on the checkout's `lib/` directory. Git can replace individual files without replacing that directory, so a running operation and a newer command from the same checkout remain mutually exclusive. This lock does not coordinate separate checkouts or direct Docker operations. When upgrading from a version that locked `lib/workspace.sh`, finish all other `b9r` operations before updating; old processes do not acquire the new lock.

The forwarding hook pulls the configured Socat image and reconciles running Compose relays. Stopped relays and their rules are left untouched; reissuing the same `b9r forward` mapping explicitly starts the relay with the configured image. Connections drop during replacement. Relays target the workspace name through Docker DNS, so recreating a workspace does not require relay state or target-ID updates. Compose update errors are returned to the caller.

## Shell completion

Every executable module must implement `MODULE --complete INDEX WORD…` and provide useful candidates for every argument position where valid values can be enumerated or queried safely. Completion is part of the module contract, not optional. `INDEX` is the one-based position of the current module argument; `WORD…` contains arguments from the first module argument through the current word, including its (possibly empty) prefix. A module may return no candidates for free-form values, positions handled by regular shell completion, or when a safe read-only lookup cannot provide candidates. Suggestions must describe values accepted by the normal command parser.

Completion must not perform the module operation, mutate resources or persistent state, or print diagnostics to stdout. Tests must cover each supported completion position and verify completion does not execute the command or change resources. The Bash and Zsh hooks only query the `b9r` executable on `PATH`; a path-qualified invocation gets custom suggestions only if it points to that same executable. For managed workspace names, source `lib/completion.sh` and use `b9r_completion_workspaces`; it performs a read-only `b9r list` with a one-second timeout and returns no names on failure or timeout.

Modules run as the user invoking the CLI. Keep them in the trusted checkout and resolve module resources from the launcher-provided `B9R_ROOT` so commands can run from any working directory.

The `setup` module presents the host setup options and verifies the workspace backend. It uses `lib/host-setup.sh` for package detection, maintenance, and runtime registration. Setup owns no listable items. The `llm-proxy` module configures or reports the [LLM proxy](setup.md#llm-proxy) using the configured engine. Interactive host setup also invokes its setup command through a hook. It owns no listable items.

## Workspace images

`b9r create --images` lists image IDs, one per line, without contacting an engine. `b9r create --list` still lists managed workspaces. Use `b9r create IMAGE as NAME` or `b9r create IMAGE --name NAME`. Use `debian-13`, not the former alias `debian:13`; Docker registry tags are not workspace image IDs.

Workspace names are 2-63 character DNS labels. They start and end with an ASCII letter or digit and may contain hyphens internally. The name is also the container hostname, so dots and underscores are not accepted.

Each workspace uses its own Compose project and the shared `images/workspace-compose.yaml`. Creating a workspace again with the same name replaces its Compose container and its local files. The shared `b9r-workspaces` network and other workspaces remain in place.

`B9R_CREATE_ARGS` supplies whitespace-separated arguments to the selected engine's build command. It applies to all workspace image builds, including setup and diagnostics. The engine interprets the arguments; there is no shell evaluation or quote parsing. To skip all build layers for a create or rebuild, use `B9R_CREATE_ARGS=--no-cache`, for example `B9R_CREATE_ARGS=--no-cache b9r rebuild dev-001`. A custom recipe may opt into the automatic update-layer key by declaring `ARG B9R_UPDATE_EPOCH` after its cacheable install steps.

The bundled recipes call `b9r-image bootstrap` once before the update-layer key and `b9r-image update` afterwards. Each mode dispatches executable files (including executable relative symlink targets) only in `/etc/b9r/image.d/bootstrap/` or `/etc/b9r/image.d/update/` in filename order, passing the mode as their only argument. Shared implementations live in `/etc/b9r/image.d/scripts/`; bootstrap-only scripts are not invoked during update. `10-apt` refreshes authenticated package lists and upgrades OS packages in update mode; tool-specific APT hooks install packages in bootstrap mode without repeating the metadata refresh. `90-cleanup` clears package caches last. A failing hook aborts the build. Do not execute project-supplied hooks or use the image dispatcher for host updates.

In a trusted checkout, add a regular `images/<id>/Dockerfile` to make an image available to create and shell completion. A lookup checks the selected recipe; CI validates the entire catalog and the default. The bundled Ubuntu 24.04 LTS image is `ubuntu-24.04`; Debian 13 remains the default. IDs start with a lowercase ASCII letter or digit and can also contain dots, underscores, and hyphens. Filesystem paths and symlinked entries and recipes are not accepted. Both bundled recipes include `ip`, `ss`, `ping`, `curl`, `dig`, `nc`, and `ps` for connectivity diagnostics. Existing workspaces do not pick up recipe changes until they are recreated.

`images/default` contains the canonical ID setup and diag use. Debian 13 remains the default. Every runtime builds the canonical recipe with `images/` as the build context. The bundled recipes share `images/default-rootfs/`; directories without a `Dockerfile` are not image IDs. See the [guest startup contract](../lib/engines/CONTRACT.md#guest-startup-contract) for the shared entrypoint and readiness commands a new distro recipe must provide.

## Diagnostics

`b9r diag` uses the selected backend and regular workspace image. It checks a basic command and inner Docker daemon readiness separately, then verifies the ready daemon by running a container without networking. On runc, Docker unavailable skips the container check without counting it as a pass. A small pinned BusyBox test image is streamed from the host engine instead of copying the workspace image into the inner daemon. The host pulls BusyBox only when it is missing from its local image cache; the inner daemon never pulls it. The outer workspace uses regular engine/runtime settings. Cleanup removes the temporary workspace and its test container. The host can keep both images cached.

To add a check, define a function in `modules/diag` and register it with `diag_check` using a unique key, a label, and the prerequisite key (or an empty string). Use the engine adapter's `engine_exec_bounded` for bounded commands in the outer workspace. A nonzero return fails the check and skips dependent checks. Output from failed checks is printed to stderr. Future network checks can depend on `dind`. Setup and configuration are separate from diagnostics.

## Engine and runtime adapters

Workspace commands call the functions in `lib/workspace.sh`. That library wires together the engine and runtime for the current MVP.

- [Engine contract](../lib/engines/CONTRACT.md) documents how `lib/engines/docker.sh` translates engine operations such as building an image, starting a container, and executing a command into Docker CLI calls.
- [Runtime selection](../lib/engines/CONTRACT.md#runtime-selection) documents how `lib/runtime.sh` supplies an OCI runtime identifier and checks its availability through the engine.

When adding a command under `modules/`, keep command-line parsing in the module and use the workspace API for container operations.

The Bash and Zsh integrations in `lib/b9r.bash` and `lib/b9r.zsh` share a wrapper that calls the executable without capturing or evaluating its output. Successful `create` and `use` calls select a workspace in the calling shell; a successful implicit `rm` clears it. Modules accept the exported `B9R_CURRENT_NAME` as a default for workspace arguments, never in preference to an explicit target. The `use` module validates the name without contacting the engine; direct executable invocations cannot change their parent shell.

## TCP forwarding

Run `b9r forward HOST:WORKSPACE:TARGET` to target an explicit workspace. With an active workspace, `b9r forward 8080` maps port 8080 to port 8080, or `b9r forward 8082:8081` maps host port 8082 to workspace port 8081. List rules with `b9r forward` and remove one with `b9r unforward HOST`.

The TCP-only `forward` and `unforward` modules manage one Compose project per host port. Each socat service publishes on all IPv4 interfaces **without authentication or encryption** and connects to the workspace name on `b9r-workspaces`; the service also joins `b9r-internet-bridge`. Check the effective Docker endpoint before using these commands: a remote selection changes rules and publishes ports on that host. Baibysitter does not change firewall or WSL settings. The workspace must be running and its service must listen on the workspace network interface, not just loopback.

Docker holds the rule inventory; there is no separate state store. Compose 2.33.1 or newer is required. A [post-down hook](../hooks/README.md#workspace-hooks) removes managed relays after `b9r rm` deletes the workspace. If that cleanup fails or a workspace is removed outside `b9r`, its relays can remain and will target any recreated workspace with the same name. Use `b9r forward` to find orphaned rules and `b9r unforward HOST` to remove them before reusing a name.
