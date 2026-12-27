# Engine adapter contract

An engine adapter is a Bash library sourced by [`lib/workspace.sh`](../workspace.sh). The workspace sources one engine adapter and one [runtime adapter](../runtimes/CONTRACT.md). The engine translates container operations into host commands. [`docker.sh`](docker.sh) and [`podman.sh`](podman.sh) share container lifecycle operations in [`oci.sh`](oci.sh). Each adapter chooses the engine CLI and defines the build command and inspect format.

Pass positional arguments separately and quote values when calling a function. For functions that return data, stdout contains the result and stderr carries diagnostics. Unless specified below, status 0 means success and a nonzero status means the operation failed. Names and label keys come from the workspace. The workspace validates the name and checks the container's supported runtime and ownership label before running a command or removing it.

| Call | Parameters | Output and behavior |
| --- | --- | --- |
| `engine_has_runtime RUNTIME` | `RUNTIME` is the exact runtime identifier from `runtime_name`. | Returns 0 if the engine advertises the identifier, 1 if it is absent, or 2 if the engine query fails. Stdout is empty. |
| `engine_build_image DOCKERFILE` | `DOCKERFILE` is the path to a readable image recipe. | Builds the recipe, prints only the image reference accepted by `engine_create_container` on stdout, and streams build progress on stderr. Both engines build from the trusted `images/` context so distro recipes can share guest files. Docker returns a `sha256:` reference; Podman returns a bare image ID. |
| `engine_create_container NAME RUNTIME LABEL_KEY IMAGE [NETWORK [LOGIN [CATALOG_ID]]]` | `NAME` is the workspace name, `RUNTIME` is the engine's runtime identifier (empty for the configured OCI default), `LABEL_KEY` is the ownership label key, and `IMAGE` is the reference returned by `engine_build_image`. Pass an optional `NETWORK` ID to use that network instead of the engine default (or an empty string when only passing `LOGIN`). Optional `LOGIN` records the intended shell account as `login:uid:gid` and adds a hostname for DNS-label names. Optional `CATALOG_ID` records the recipe used by workspace update. | Creates a stopped container with the label `LABEL_KEY=true`. Prints the container ID. |
| `engine_start_container CONTAINER_ID` | `CONTAINER_ID` is the ID returned by create or metadata lookup. | Starts the container. Stdout is empty. Readiness is checked separately. |
| `engine_container_metadata NAME LABEL_KEY` | `NAME` is the existing container's name. `LABEL_KEY` selects the ownership label. | Prints one line with the ID, runtime identifier, and label value, in that order, separated by spaces. The Docker adapter validates the full container ID. An absent label yields an empty value. The workspace requires the value `true` and a supported runtime identifier or the `builtin` marker on native-runtime workspaces. |
| `engine_provision_workspace_user CONTAINER_ID LOGIN UID GID` | Numeric non-root IDs and a validated Debian login. | Creates a local account with a home in a newly created workspace by running `/usr/local/bin/b9r-provision-user` as root, under a 15-second host-side timeout. Refuses existing identities or homes. The caller removes the new workspace if provisioning fails. |
| `engine_workspace_shell_user CONTAINER_ID` | The ID of a verified workspace. | Prints the recorded `login:uid:gid` or empty output for an older workspace. |
| `engine_workspace_image_id CONTAINER_ID` | The ID of a verified workspace. | Prints the recorded recipe ID or empty output for an older workspace or probe. |
| `engine_list_containers LABEL_KEY` | `LABEL_KEY` is the ownership label key to filter on. | Prints one container name per line for containers with `LABEL_KEY=true`, including stopped containers. An empty list produces empty stdout and status 0. |
| `engine_wait_for_command SECONDS CONTAINER_ID COMMAND [ARG…]` | `SECONDS` is a positive timeout in seconds. `CONTAINER_ID` is the target. `COMMAND` and its arguments are separate arguments as they should be received inside the container. | Repeats the command until it exits successfully or the deadline expires. Probe output is discarded. The Docker implementation waits one second between failed probes and GNU `timeout` returns 124 if the deadline expires normally. |
| `engine_workspace_dind_status CONTAINER_ID` | `CONTAINER_ID` is a new workspace ID. | Runs the guest status command as root with a host-side timeout. Success prints exactly `ready` or `unavailable`. An exec failure or invalid response is not a best-effort daemon failure. |
| `engine_run_command CONTAINER_ID USER TTY COMMAND [ARG…]` | `USER` is the container user or an empty string to use the container default. `TTY` is `true` to allocate a terminal or `false` otherwise. Keep both argument positions even when using defaults. `COMMAND` and its arguments are separate arguments. | With Docker, uses `exec` to replace the invoking shell with the engine client. Inherits standard streams, keeps stdin attached, and passes the command and arguments through without shell evaluation. The exit status is the command's status on normal execution, or the engine client's failure status. Use as the last action in the caller. |
| `engine_container_logs CONTAINER_ID` | `CONTAINER_ID` identifies the container. | Streams recent container logs to the caller. The Docker adapter requests the last 40 lines and preserves the container's stdout and stderr streams. The workspace redirects these logs to stderr when reporting a failed start. |
| `engine_remove_container CONTAINER_ID` | `CONTAINER_ID` identifies the container to delete. | Forcibly removes the container, stopping it if necessary. Stdout is empty. The caller must check ownership before removing an existing workspace. |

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

A distro recipe uses root as the default container user and installs Bash, GNU coreutils, Docker CLI and daemon, and `tini`. The bundled recipes copy [`images/default-rootfs/`](../../images/default-rootfs/) to `/`, including the executable `/usr/local/bin/b9r-provision-user`. Their `bootstrap.sh` makes `/usr/local/bin/b9r-dind` executable and points `/run/docker.sock` at `/run/b9r-dind/docker.sock`. Set the entrypoint to `/usr/bin/tini -- /usr/local/bin/b9r-dind start`. Install normal workspace account tools (groupadd/useradd); existing accounts, IDs and homes must not collide with provisioning. No distro release string is used for readiness.

The entrypoint owns and starts `dockerd` in the guest independently of workspace liveness. It bounds startup and stops a partial daemon before reporting `unavailable`, leaving the guest alive. `/usr/local/bin/b9r-dind status` verifies the daemon at its own Unix socket. `/usr/local/bin/b9r-dind docker …` targets only that verified guest endpoint with a private client config, never an ambient host or context. Diag uses that command at each nested level; Baibysitter adds no workspace mounts or privileges. Existing workspaces are not migrated.
