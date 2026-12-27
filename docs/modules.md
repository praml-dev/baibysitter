# b9r module contract

A module is an executable file named after its command in `modules/`. Use lowercase letters, digits and hyphens, beginning with a letter. Keep shared code under `lib/`. The reserved names are `list`, `help`, and `update`.

| Invocation | Contract |
| --- | --- |
| `b9r NAME ARG…` | Execute `modules/NAME` with the original arguments, working directory, environment, standard streams, and exit status. |
| `b9r NAME help` | Execute `modules/NAME --help` when `help` is the only module argument. `--help` and `-h` are equivalent. Print usage to stdout and exit zero. Help should work without runtime dependencies. |
| `b9r --commands` | Write the built-in command names and available module names to stdout, one per line, without running any module. Used for Bash completion. |
| `b9r list` | Call every module with `--list`, in name order, with stdin connected to `/dev/null`. Write one item per line to stdout. Exit zero with empty output if the module owns no listable items. Diagnostics go to stderr. b9r continues after module failures and exits nonzero if any module failed. |

## Updating

`b9r update` fast-forwards the current branch from the official repository, then runs the tracked executable hooks directly under `hooks/update/` in filename order. A hook owns its input, resource checks, and update behavior; the dispatcher closes the Git lock before invoking it. The LLM-proxy, workspace and forwarding-relay update flows are hooks. Hook failure stops later hooks; Git and already-completed updates are not rolled back. Retry with `b9r update` after correcting the cause.

To add update behavior for a feature, place an executable regular file directly under `hooks/update/`. Do not add a per-feature branch to `b9r`. Hooks are invoked from the new `HEAD`, and only hooks present in that tracked tree are run; untracked files and nested directories are ignored. Direct children run in lexicographic filename order, so use a stable prefix when ordering matters. The LLM-proxy hook redirects stdin; the workspace hook uses `/dev/tty` for its destructive confirmation.

In a terminal, update then asks for each workspace on the selected engine (including stopped ones). Verify the engine connection before approving. Enter defaults to keeping the workspace. Every workspace created by the current `b9r create` records its catalog image ID. A temporary setup or diagnostic probe has no recipe and is skipped. A managed workspace without a recorded recipe is reported as an error; update does not guess or offer a legacy recipe migration. Without a terminal, Git and noninteractive update hooks still run; the workspace hook skips recreation.

An approved workspace image is rebuilt with a fresh base-image pull and no layer cache before the old workspace is removed. Recreation uses the same workspace name and the current engine/runtime selection. **The new workspace starts fresh: local files, installed software and nested containers are not carried over.** TCP forwarding connections are interrupted, but managed forwarding rules are kept as labeled relay containers and restored against the new workspace ID after successful creation. The normal remove/create path revokes and issues inference keys where applicable. A build failure leaves the old workspace intact. A failure after deletion cannot restore workspace data; recreate the workspace with `b9r create IMAGE as NAME`, then `b9r update` to repair forwarding rules if needed. Export or back up anything you want to keep before accepting.

Workspace creation/removal, forwarding changes and local proxy setup/update use a shared lock on the checkout's `lib/` directory. Git can replace individual files without replacing that directory, so a running operation and a newer command from the same checkout remain mutually exclusive. This lock does not coordinate separate checkouts or direct Docker operations. When upgrading from a version that locked `lib/workspace.sh`, finish all other `b9r` operations before updating; old processes do not acquire the new lock.

The forwarding hook also pulls the configured socat image and updates existing managed Docker relays, preserving each rule and its running/stopped state. Connections drop during replacement. Invalid or orphaned rules are reported rather than silently retargeted: a rule is retargeted only when its old workspace ID is confirmed absent and a managed workspace of the same name exists. During replacement, a staged managed relay container retains the rule and desired state until the canonical relay is verified. A failed relay replacement can be retried with `b9r update`; no manual rule reconstruction is needed. A CLI that predates these update hooks may need a second `b9r update` after fetching this feature.

## Bash completion

An executable module may implement `MODULE --complete INDEX WORD…` to print completion candidates, one per line, and exit zero. `INDEX` is the one-based position of the current module argument; `WORD…` contains arguments from the first module argument through the current word, including its (possibly empty) prefix. Completion must not perform the module operation, mutate resources or persistent state, or print diagnostics to stdout. Return no candidates when regular Bash completion should handle the current word. Suggestions must describe values accepted by the normal command parser. The Bash hook only queries the `b9r` executable on `PATH`; a path-qualified invocation gets custom suggestions only if it points to that same executable. For managed workspace names, source `lib/completion.sh` and use `b9r_completion_workspaces`; it performs a read-only `b9r list` with a one-second timeout and returns no names on failure or timeout.

Modules run as the user invoking the CLI. Keep them in the trusted checkout and resolve module resources relative to the module file so commands can run from any working directory.

The `setup` module presents the host setup options and verifies the workspace backend. It uses `lib/host-setup.sh` for package detection, maintenance, and runtime registration. Setup owns no listable items. The `llm-proxy` module explicitly provisions or reports the optional proxy using the configured engine, independently of host setup. It also owns no listable items.

## Workspace images

`b9r create --images` lists image IDs, one per line, without contacting an engine. `b9r create --list` still lists managed workspaces. Use `b9r create IMAGE as NAME` or `b9r create IMAGE --name NAME`. Use `debian-13`, not the former alias `debian:13`; Docker registry tags are not workspace image IDs.

`B9R_CREATE_ARGS` supplies whitespace-separated arguments to the selected engine's build command. It applies to all workspace image builds, including setup and diagnostics. The engine interprets the arguments; there is no shell evaluation or quote parsing. To skip the build cache for one create invocation, run `B9R_CREATE_ARGS="--no-cache" b9r create debian-13 as dev-001`.

In a trusted checkout, add a regular `images/<id>/Dockerfile` to make an image available to create and Bash completion. The bundled Ubuntu 24.04 LTS image is `ubuntu-24.04`; Debian 13 remains the default. IDs start with a lowercase ASCII letter or digit and can also contain dots, underscores, and hyphens. Filesystem paths and symlinked entries and recipes are not accepted. Both bundled recipes include `ip`, `ss`, `ping`, `curl`, `dig`, `nc`, and `ps` for connectivity diagnostics. Existing workspaces do not pick up recipe changes until they are recreated.

`images/default` contains the canonical ID setup and diag use. Debian 13 remains the default. Every runtime builds the canonical recipe with `images/` as the build context. The bundled recipes share `images/default-rootfs/`; directories without a `Dockerfile` are not image IDs. See the [guest startup contract](../lib/engines/CONTRACT.md#guest-startup-contract) for the shared entrypoint and readiness commands a new distro recipe must provide.

## Diagnostics

`b9r diag` uses the selected backend and the workspace image. It checks a basic command and inner daemon readiness separately, then verifies each ready inner daemon by running a container. On builtin, Docker unavailable skips both nested checks without counting either as a pass. The nested checks disable the test containers' networking and load the workspace image from the existing engine to avoid an inner image pull. The second Docker daemon starts in a privileged test container **inside** the temporary workspace and uses the VFS storage driver. The outer workspace uses the regular engine/runtime settings. Cleanup removes the temporary workspace and its nested containers. The host can keep the built image cached.

To add a check, define a function in `modules/diag` and register it with `diag_check` using a unique key, a label, and the prerequisite key (or an empty string). Use `diag_exec` for commands in the outer workspace. A nonzero return fails the check and skips dependent checks. Output from failed checks is printed to stderr. Future network checks can depend on `dind` or `dindind` as appropriate. Setup and configuration are separate from diagnostics.

## Engine and runtime adapters

Workspace commands call the functions in `lib/workspace.sh`. That library wires together the engine and runtime for the current MVP.

- [Engine contract](../lib/engines/CONTRACT.md) documents how `lib/engines/docker.sh` translates engine operations such as building an image, starting a container, and executing a command into Docker CLI calls.
- [Runtime contract](../lib/runtimes/CONTRACT.md) documents how `lib/runtimes/sysbox.sh` supplies the runtime identifier and checks its availability through the engine.

When adding a command under `modules/`, keep command-line parsing in the module and use the workspace API for container operations. Additional engines and runtimes can implement the corresponding adapter functions. This MVP includes the Docker engine and the Sysbox runtime.

The Bash integration in `lib/b9r.bash` calls the executable without capturing or evaluating its output. Successful `create` and `use` calls select a workspace in the calling Bash shell; a successful implicit `rm` clears it. Modules accept the exported `B9R_CURRENT_NAME` as a default for workspace arguments, never in preference to an explicit target. The `use` module validates the name without contacting the engine; direct executable invocations cannot change their parent shell.

The TCP-only `forward` and `unforward` modules are intended for local Docker. They require the Docker engine but do not verify that the selected daemon is local. Check the effective Docker endpoint before running them: a remote selection lists or changes rules on that daemon, and new rules publish on that host. There is one labeled socat relay container per mapping on `b9r-workspaces`, using a pinned image. Docker holds the rule inventory; there is no separate state store.
