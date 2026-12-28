# Engine and runtime contract

An engine adapter is a Bash library sourced by [`lib/workspace.sh`](../workspace.sh). The workspace sources one engine adapter before loading [runtime selection](#runtime-selection). The engine translates container operations into host commands. [`docker.sh`](docker.sh) sources common container lifecycle operations from [`oci.sh`](oci.sh). Podman is reserved as an unsupported placeholder.

Pass positional arguments separately and quote values when calling a function. For functions that return data, stdout contains the result and stderr carries diagnostics. Unless specified below, status 0 means success and a nonzero status means the operation failed. Names and label keys come from the workspace. The workspace validates the name and checks the container's supported runtime and ownership label before running a command or removing it.

| Call | Parameters | Output and behavior |
| --- | --- | --- |
| `engine_has_runtime RUNTIME` | `RUNTIME` is the exact runtime identifier from `runtime_name`. | Returns 0 if the engine advertises the identifier, 1 if it is absent, or 2 if the engine query fails. Stdout is empty. |
| `engine_build_image DOCKERFILE` | `DOCKERFILE` is the path to a readable image recipe. | Builds the recipe, prints only the image reference accepted by `engine_create_container` on stdout, and streams build progress on stderr. The engine builds from the trusted `images/` context so distro recipes can share guest files. Docker returns a `sha256:` reference. |
| `engine_create_container NAME RUNTIME LABEL_KEY IMAGE [NETWORK [LOGIN [CATALOG_ID]]]` | `NAME` is the workspace name, `RUNTIME` is the engine's runtime identifier (empty for the configured OCI default), `LABEL_KEY` is the ownership label key, and `IMAGE` is the reference returned by `engine_build_image`. Pass an optional `NETWORK` ID to use that network instead of the engine default (or an empty string when only passing `LOGIN`). Optional `LOGIN` records the intended shell account as `login:uid:gid` and adds a hostname for DNS-label names. Optional `CATALOG_ID` records the recipe used by workspace update. | Creates a stopped container with the label `LABEL_KEY=true`. Prints the container ID. |
| `engine_start_container CONTAINER_ID` | `CONTAINER_ID` is the ID returned by create or metadata lookup. | Starts the container. Stdout is empty. Readiness is checked separately. |
| `engine_container_metadata NAME LABEL_KEY [FIELD]` | `NAME` is the existing container's name. `LABEL_KEY` selects the ownership label. Optional `FIELD` is `shell-user`, `image`, or `network` (state and workspace bridge ID). No caller supplies a Go template. | Prints the ID, runtime identifier, and whether the ownership label is `true`. Additional fields start on a new line in the same inspection. The workspace verifies the full ID, ownership, and supported runtime. |
| `engine_provision_workspace_user CONTAINER_ID LOGIN UID GID` | Numeric non-root IDs and a validated Debian login. | Creates a local account with a home in a newly created workspace by running `/usr/local/bin/b9r-provision-user` as root, under a 15-second host-side timeout. Refuses existing identities or homes. The caller removes the new workspace if provisioning fails. |
| `engine_list_containers LABEL_KEY` | `LABEL_KEY` is the ownership label key to filter on. | Prints one container name per line for containers with `LABEL_KEY=true`, including stopped containers. An empty list produces empty stdout and status 0. |
| `engine_wait_for_command SECONDS CONTAINER_ID COMMAND [ARG…]` | `SECONDS` is a positive timeout in seconds. `CONTAINER_ID` is the target. `COMMAND` and its arguments are separate arguments as they should be received inside the container. | Repeats the command until it exits successfully or the deadline expires. Probe output is discarded. The Docker implementation waits one second between failed probes and GNU `timeout` returns 124 if the deadline expires normally. |
| `engine_workspace_dind_status CONTAINER_ID` | `CONTAINER_ID` is a new workspace ID. | Runs the guest status command as root with a host-side timeout. Success prints exactly `ready` or `unavailable`. An exec failure or invalid response is not a best-effort daemon failure. |
| `engine_run_command CONTAINER_ID USER TTY COMMAND [ARG…]` | `USER` is the container user or an empty string to use the container default. `TTY` is `true` to allocate a terminal or `false` otherwise. Keep both argument positions even when using defaults. `COMMAND` and its arguments are separate arguments. | With Docker, uses `exec` to replace the invoking shell with the engine client. Inherits standard streams, keeps stdin attached, and passes the command and arguments through without shell evaluation. The exit status is the command's status on normal execution, or the engine client's failure status. Use as the last action in the caller. |
| `engine_container_logs CONTAINER_ID [DURATION]` | `CONTAINER_ID` identifies the container. | Streams recent container logs to the caller. The Docker adapter requests the last 40 lines and preserves the container's stdout and stderr streams. The workspace redirects these logs to stderr when reporting a failed start. |
| `engine_remove_container CONTAINER_ID [DURATION]` | `CONTAINER_ID` identifies the container to delete. | Forcibly removes the container, stopping it if necessary. Stdout is empty. The caller must check ownership before removing an existing workspace. |

## Additional host operations

The engine adapter owns all container CLI flags and inspection templates. Callers authorize resource ownership and orchestrate lifecycle operations. IDs and state are engine records; no Docker-specific template is passed across the boundary.

| Operation | Contract |
| --- | --- |
| `engine_container_name ID`, `engine_container_state ID`, `engine_container_id NAME` | Print the name (including the engine's leading slash), state, or ID. |
| `engine_find_container_name NAME` | Print IDs matching a canonical relay name; use only validated names. |
| `engine_container_exists ID` | 0 if present, 1 if absent, 2 if the query fails. |
| `engine_stop_container ID`, `engine_rename_container ID NAME` | Stop or rename an already verified container. |
| `engine_pull_image IMAGE [DURATION]`, `engine_image_id IMAGE` | Pull an image or print its locally resolved image ID. |
| `engine_image_available IMAGE [DURATION]`, `engine_save_image IMAGE [DURATION]` | Test local availability or stream an image archive. |
| `engine_exec_bounded ID DURATION INTERACTIVE COMMAND [ARG…]` | Bounded guest execution; attach stdin only for `true`. |
| `engine_list_rebuildable_workspaces LABEL_KEY` | List owned, recipe-tagged workspace names, bounded to five seconds. |

Optional durations use GNU timeout syntax and preserve timeout exit status. Guest Docker-in-Docker CLI commands are intentionally guest-specific.

## Forwarding capability

Implemented in [docker-forward.sh](docker-forward.sh), sourced by the Docker adapter. Queries print space-separated records, one per relay. The field order is documented below. Lifecycle and validation remain in `lib/forward.sh`; an empty query is success.

| Operation | Output / behavior |
| --- | --- |
| `engine_forward_find HOST_PORT` | ID, workspace, target ID, target port for owned TCP relays. |
| `engine_forward_list` | ID, state, host port, workspace, target port, target ID. |
| `engine_forward_records` | ID, name, workspace, target ID, host port, target port, state, protocol for all managed relays. |
| `engine_forward_targets` / `engine_forward_named_targets` | ID or name, workspace, target ID for all managed relays. |
| `engine_forward_ports` | One TCP host port per line. |
| `engine_forward_verify_record ID` | State, ownership, protocol, workspace, target ID, host port, target port. |
| `engine_forward_replace_record ID` | Image ID, target ID, state, ownership, protocol, workspace, host port, target port. |
| `engine_forward_create HOST_PORT WORKSPACE TARGET_PORT TARGET_ID STATE IMAGE NETWORK` | Prepare the egress bridge and create the labeled relay in running or stopped state using both bridges and TCP publication. Caller holds the workspace lock and has validated the target. |

## CLIProxyAPI capability

[docker-proxy.sh](docker-proxy.sh) owns the Docker CLI mapping for the managed service. Every operation below takes an explicit socket as its first argument (empty selects the current context). The service orchestration closes lifecycle lock FDs around these calls. The adapter pins the requested socket and uses the existing operation-specific timeouts; the interactive CLI call has no deadline. The caller verifies ownership before mutation.

| Operation (after SOCKET) | Record / behavior |
| --- | --- |
| `engine_proxy_inspect NAME` | ID, state, owner label. |
| `engine_proxy_names`, `engine_proxy_volume_names` | All container or volume names, one per line. |
| `engine_proxy_volume_owner VOLUME`, `engine_proxy_volume_create VOLUME` | Read the owner label or create a labeled service data volume. |
| `engine_proxy_target_image IMAGE`, `engine_proxy_container_image ID` | Local target image ID or current container image ID. |
| `engine_proxy_ports ID configured\|active` | Host address and port mappings, one per line. |
| `engine_proxy_entrypoint ID`, `engine_proxy_mounts ID` | Launch command/arguments or type, name, destination, writable mount records. |
| `engine_proxy_network_layout ID STRICT` | Verify both owned bridges and the service attachment, including custom network fields when STRICT is `yes`; print workspace bridge ID. |
| `engine_proxy_fingerprint ID` | Hash standard container settings, ignoring image, default hostname and port bindings; fail for unexpected hostname or inspection format. |
| `engine_proxy_config_record ID`, `engine_proxy_diff ID` | Launch path, args, network mode and env records; or writable-layer changes. |
| `engine_proxy_container_name ID`, `engine_proxy_workspace_names`, `engine_proxy_workspace_record NAME_OR_ID` | Container name; owned workspace names; or workspace ID, name, runtime, ownership, running flag, account and bridge ID. |
| `engine_proxy_create NAME IMAGE BIND VOLUME PULL_POLICY` | Create the stopped, labeled service, attached to both bridges, optional publication and owned data volume. Policy is `default` or `never`. |
| `engine_proxy_start ID`, `engine_proxy_stop ID`, `engine_proxy_remove ID FORCE`, `engine_proxy_rename ID NAME`, `engine_proxy_pull IMAGE` | Bounded service lifecycle operations; FORCE is true/false. |
| `engine_proxy_data_run DURATION VOLUME IMAGE INTERACTIVE ARG…` | Temporary Bash helper with no network and the data volume mounted at /data, optionally attaching stdin. Args are **guest** arguments. |
| `engine_proxy_exec DURATION ID MODE COMMAND [ARG…]` | Bounded guest command with mode `normal`, `stdin`, or `root-stdin`. |
| `engine_proxy_cli_exec ID TTY ARG…` | Pass arguments and streams to the fixed CLIProxyAPI binary, with optional terminal. |
| `engine_proxy_relay_up FILE PROJECT IMAGE BIND TARGET WAIT_SECONDS` | Validate and start the Compose-managed Socat relay, then wait for its healthcheck. The caller validates the IPv4 bind and owns the lifecycle lock. |
| `engine_proxy_relay_find PROJECT` | Compose relay container IDs for the project, one per line; empty output means absent. |
| `engine_proxy_relay_inspect ID` | ID, state, health, and the relay ownership label. |
| `engine_proxy_relay_ports ID configured\|active` | Host address and port mappings, one per line. |
| `engine_proxy_relay_remove ID` | Force-remove only a container carrying `dev.baibysitter.proxy-relay=cliproxyapi`; refuse other containers. |

CLIProxyAPI retains its current configuration, password and key management,
readiness and replacement orchestration. The relay uses the Compose capability
below; this increment does not yet change the CLIProxyAPI container lifecycle.

## Docker Compose capability

The Docker adapter sources [docker-compose.sh](docker-compose.sh). Compose is
optional until a service uses it. Its minimum version is 2.33.1 (support for
`gw_priority`); the existing Docker Engine network requirements still apply.

| Operation | Contract |
| --- | --- |
| `engine_compose_version [SOCKET]` | Print the Compose CLI plugin version without querying the daemon. |
| `engine_require_compose [SOCKET]` | Require a compatible release or fail with a setup hint. |
| `engine_compose_config SOCKET FILE PROJECT` | Validate a trusted declaration without changing Docker resources. |
| `engine_compose_up SOCKET FILE PROJECT SERVICE WAIT_SECONDS` | Reconcile only the specified service and wait for Compose health (or running state if no healthcheck is defined). Return failure on error or timeout. |

All project calls require an absolute declaration path and an explicit project
name; they ignore ambient `COMPOSE_*` settings and implicit `.env` files.
The caller supplies configuration values explicitly, authorizes resource
ownership and validates external networks before mutation. Services must declare
meaningful healthchecks; callers rely on `up --wait` rather than implementing a
second readiness loop. The adapter does not remove projects, unrelated services,
volumes or orphans. Proxy setup and status report the relay through these
operations; publish/unpublish reconcile only the relay. The CLIProxyAPI service
container keeps its existing lifecycle until a later increment moves it to
Compose.

## Runtime selection

[`lib/runtime.sh`](../runtime.sh) is sourced after the engine adapter. The workspace selects one of the supported public names with `runtime_select sysbox|gvisor|builtin`. This records the engine runtime identifier and DinD policy without changing engine IDs or package names.

| Call | Parameters | Output and behavior |
| --- | --- | --- |
| `runtime_select` | Exactly one of `sysbox`, `gvisor`, or `builtin`. | Returns 0 and configures the shared functions, or 2 for an unsupported name. Sysbox maps to `sysbox-runc`, gVisor to `runsc`, and builtin to an empty name. |
| `runtime_name` | None; after selection. | Prints the engine runtime identifier. Builtin prints an empty line, selecting the engine default. |
| `runtime_require_available` | None; engine adapter already sourced and runtime selected. | Returns 0 when available. Named runtimes use `engine_require_runtime`; builtin checks `engine_info`. No install or configuration is performed. |
| `runtime_dind_required` | None; after selection. | Returns 0 for Sysbox and gVisor and 1 for builtin. |

Workspace creation passes the output of `runtime_name` to `engine_create_container`. Existing runtime identifiers reported by `engine_container_metadata` remain supported independently of the current selection.

## Example call sequence

```bash
runtime=$(runtime_name)
runtime_require_available
image=$(engine_build_image "$workspace_root/images/debian-13/Dockerfile")
id=$(engine_create_container dev-001 "$runtime" dev.baibysitter.managed "$image")
engine_start_container "$id"
engine_wait_for_command 60 "$id" /bin/true
workspace_check_dind "$id"
```

See [`lib/workspace.sh`](../workspace.sh) for account provisioning, mapping the result to runtime policy, and workspace cleanup.

## Guest startup contract

A distro recipe uses root as the default container user and installs Bash, GNU coreutils, Docker CLI and daemon, and `tini`. The bundled recipes stage [`images/default-rootfs/`](../../images/default-rootfs/) and call its `b9r-image bootstrap` from the staging directory. Before running hooks, the script makes overlay files readable and directories traversable without making data files executable, then merges the overlay into `/`. This keeps base directory permissions intact even when the checkout was created under `umask 077`. The overlay includes the executable `/usr/local/bin/b9r-provision-user`. The bootstrap skeleton hook makes `/usr/local/bin/b9r-dind` executable and points `/run/docker.sock` at `/run/b9r-dind/docker.sock`. Set the entrypoint to `/usr/bin/tini -- /usr/local/bin/b9r-dind start`. Install normal workspace account tools (groupadd/useradd); existing accounts, IDs and homes must not collide with provisioning. No distro release string is used for readiness.

The entrypoint owns and starts `dockerd` in the guest independently of workspace liveness. It bounds startup and stops a partial daemon before reporting `unavailable`, leaving the guest alive. `/usr/local/bin/b9r-dind status` verifies the daemon at its own Unix socket. `/usr/local/bin/b9r-dind docker …` targets only that verified guest endpoint with a private client config, never an ambient host or context. Diag uses that command at each nested level; Baibysitter adds no workspace mounts or privileges. Existing workspaces are not migrated.
