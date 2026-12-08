# b9r module contract

A module is an executable file named after its command in `modules/`. Use lowercase letters, digits and hyphens, beginning with a letter. Keep shared code under `lib/`. The reserved names are `list`, `help`, and `update`.

| Invocation | Contract |
| --- | --- |
| `b9r NAME ARG…` | Execute `modules/NAME` with the original arguments, working directory, environment, standard streams, and exit status. |
| `b9r NAME help` | Execute `modules/NAME --help` when `help` is the only module argument. `--help` and `-h` are equivalent. Print usage to stdout and exit zero. Help should work without runtime dependencies. |
| `b9r list` | Call every module with `--list`, in name order, with stdin connected to `/dev/null`. Write one item per line to stdout. Exit zero with empty output if the module owns no listable items. Diagnostics go to stderr. b9r continues after module failures and exits nonzero if any module failed. |

`b9r update` is built in. `b9r update help` explains it. Updates use Git to fast-forward the currently checked-out branch from the official repository. Review and resolve local tracked changes or divergent history before updating.

Modules run as the user invoking the CLI. Keep them in the trusted checkout and resolve module resources relative to the module file so commands can run from any working directory.

The `setup` module presents the host setup options and verifies the workspace backend. It uses `lib/host-setup.sh` for package detection, maintenance, and runtime registration. Setup owns no listable items.

## Engine and runtime adapters

Workspace commands call the functions in `lib/workspace.sh`. That library wires together the engine and runtime for the current MVP.

- [Engine contract](../lib/engines/CONTRACT.md) documents how `lib/engines/docker.sh` translates engine operations such as building an image, starting a container, and executing a command into Docker CLI calls.
- [Runtime contract](../lib/runtimes/CONTRACT.md) documents how `lib/runtimes/sysbox.sh` supplies the runtime identifier and checks its availability through the engine.

When adding a command under `modules/`, keep command-line parsing in the module and use the workspace API for container operations. Additional engines and runtimes can implement the corresponding adapter functions. This MVP includes the Docker engine and the Sysbox runtime.
