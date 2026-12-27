# Runtime adapter contract

`lib/runtimes/oci.sh` is sourced after the engine adapter. The workspace selects one of the supported public names with `runtime_select sysbox|gvisor|builtin`; this records the engine runtime identifier and DinD policy without changing engine IDs or package names.

| Call | Parameters | Output and behavior |
| --- | --- | --- |
| `runtime_select` | Exactly one of `sysbox`, `gvisor`, or `builtin`. | Returns 0 and configures the shared functions, or 2 for an unsupported name. Sysbox maps to `sysbox-runc`, gVisor to `runsc`, and builtin to an empty name. |
| `runtime_name` | None; after selection. | Prints the engine runtime identifier. Builtin prints an empty line, selecting the engine default. |
| `runtime_require_available` | None; engine adapter already sourced and runtime selected. | Returns 0 when available. Named runtimes use `engine_require_runtime`; builtin checks `engine_info`. No install/configuration is performed. |
| `runtime_dind_required` | None; after selection. | Returns 0 for Sysbox and gVisor and 1 for builtin. |

Workspace callers may continue passing `runtime_name` to `engine_create_container`. Existing runtime identifiers reported by `engine_container_metadata` remain supported independently of this selection API.
