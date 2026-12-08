# Runtime adapter contract

A runtime adapter is a Bash library sourced by [`lib/workspace.sh`](../workspace.sh) after the [engine adapter](../engines/CONTRACT.md). It supplies the engine's runtime identifier and checks whether the active engine supports it. The default adapter is [`sysbox.sh`](sysbox.sh). [`gvisor.sh`](gvisor.sh) supplies the experimental Docker + gVisor runtime. [`builtin.sh`](builtin.sh) uses the engine's configured default OCI runtime.

| Call | Parameters | Output and behavior |
| --- | --- | --- |
| `runtime_name` | None. | Prints the engine runtime identifier. The builtin adapter returns success with empty output, allowing the engine to select its default. Sysbox returns `sysbox-runc` and gVisor returns `runsc`. The workspace passes this value to `engine_create_container` and accepts supported runtime identifiers from `engine_container_metadata` for existing workspaces. |
| `runtime_require_available` | None. The engine adapter must already be sourced. | Calls `engine_has_runtime "$(runtime_name)"` and returns 0 when available. The Sysbox adapter prints a diagnostic to stderr and returns 1 if the check fails. Stdout is empty, and the check does not install or configure the runtime. |

## Example call sequence

```bash
runtime_require_available
runtime=$(runtime_name)
id=$(engine_create_container "$name" "$runtime" "$label_key" "$image")
```

The workspace checks availability before building an image. Container creation, startup, execution, and removal use the engine contract.
