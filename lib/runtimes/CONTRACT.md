# Runtime adapter contract

A runtime adapter is a Bash library sourced by [`lib/workspace.sh`](../workspace.sh) after the [engine adapter](../engines/CONTRACT.md). It supplies the engine's runtime identifier, checks whether the active engine supports it, and selects the DinD failure policy. The default adapter is [`sysbox.sh`](sysbox.sh). [`gvisor.sh`](gvisor.sh) supplies the experimental Docker + gVisor runtime. [`builtin.sh`](builtin.sh) uses the engine's configured default OCI runtime.

| Call | Parameters | Output and behavior |
| --- | --- | --- |
| `runtime_name` | None. | Prints the engine runtime identifier. The builtin adapter returns success with empty output, allowing the engine to select its default. Sysbox returns `sysbox-runc` and gVisor returns `runsc`. The workspace passes this value to `engine_create_container` and accepts supported runtime identifiers from `engine_container_metadata` for existing workspaces. |
| `runtime_require_available` | None. The engine adapter must already be sourced. | Returns 0 when available. Stdout is empty, and the check does not install or configure the runtime. |
| `runtime_dind_required` | None. | Returns 0 for Sysbox and experimental gVisor (DinD required), 1 for builtin on either engine (best effort). A confirmed guest daemon failure is fatal on required runtimes. Builtin tolerates only a reported Docker-unavailable result after guest cleanup, not workspace, account, or engine exec failures. |

## Example call sequence

```bash
runtime_require_available
runtime=$(runtime_name)
id=$(engine_create_container "$name" "$runtime" "$label_key" "$image")
```

The workspace checks availability before building an image. Container creation, startup, execution, and removal use the engine contract.
