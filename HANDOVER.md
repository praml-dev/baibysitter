# Installer and host setup handover

This change targets the Bash CLI on `praml-dev/baibysitter` main. The legacy `praml-dev/devcontainer` repository has the earlier runtime investigation and its own repository instructions. [Baibysitter draft PR #2](https://github.com/praml-dev/baibysitter/pull/2) is a separate Go implementation. The installer/setup branch follows the Bash implementation already on main. See [draft PR #5 and its checks](https://github.com/praml-dev/baibysitter/pull/5).

- Bootstrap reuses the fast-forward updater and calls setup through the installed checkout.
- `modules/setup` uses the normal `b9r` module dispatcher. Host package detection and maintenance live in `lib/host-setup.sh`. The workspace loads the selected Docker or Podman adapter, and both share the container commands in `lib/engines/oci.sh`.
- `b9r setup` asks which engine and runtime to maintain, confirms each package change, and verifies the supported workspace backend before saving local defaults. See [host setup](docs/setup.md) for the approval model and supported combinations.
- The [Linux pull-request workflow](.github/workflows/bash-mvp.yml) checks the installer against Git fixtures, tests config precedence and failed setup with fake engine commands, and exercises Docker + Sysbox with nested Docker on the hosted runner.
- The [Ubuntu 24.04 PR run](https://github.com/praml-dev/baibysitter/actions/runs/47986765199) passed Bash syntax checks, simulated bootstrap and package maintenance, the actual checkout/update, a live checksum-verified Sysbox install through setup, and a nested Debian 13 container.
- APT package installs in the bootstrap and setup use noninteractive debconf and list-only `needrestart`. Enter accepts first installs and declines updates.
- Interactive setup verifies Docker access before runtime maintenance. It offers standard local Docker group membership explicitly and can run the probe with the refreshed group via `sg`. For local rootless Podman it checks ID mappings and offers APT installation of missing `uidmap` helpers.
- Fresh Debian and WSL installs and live Docker/Podman or runtime package upgrades need verification on a disposable host. Podman support is experimental and uses the native OCI runtime with the plain Debian image. Podman with an external runtime and gVisor's nested development workloads remain unverified.

## Workspace diagnostics

`b9r diag` reports the selected backend and checks the regular default workspace, readiness of its inner Docker daemon, and a real container run. The tests distinguish failures from dependents that could not run. The container check uses a pinned BusyBox image from the host cache and no external container networking. See [the module contract](docs/modules.md#diagnostics) to add checks with explicit prerequisites.
