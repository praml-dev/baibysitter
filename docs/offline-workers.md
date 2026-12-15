# Offline workers

Use this opt-in workspace profile for staged, supervised offline jobs. It is separate from `b9r create debian:13` and does not use or set up an inner Docker daemon or model access.

## Prepare and launch

The host operator must have access to Docker's standard local socket, already have gVisor (`runsc`) configured, and run as a **non-root** user. Choose a reviewed, locally cached image by full `sha256:…` image ID. The image must provide `/bin/sleep`, a POSIX shell and `id`; it must not declare volumes. Baibysitter does not pull or build an image for this profile.

The coordinator prepares an absolute, canonical directory owned by the caller with permissions `0700` and two subdirectories:

- `input/`: approved task context and pinned, metadata-free source snapshots;
- `skills/`: the full reviewed skill directory tree, with sibling skills and references intact.

Use ordinary caller-owned files and directories without Git administration, symlinks, hard-linked files, mountpoints or special files. Stage under trustworthy parents (a private directory or the system's sticky temporary directory). Use a local Docker daemon that sees the same staging filesystem as the caller. Stage only data that the worker is allowed to read. A read-only bind prevents writes, not disclosure. Do not mount a home directory, live checkout, credential store or shared cache. Keep the staging tree stable until successful removal is confirmed.

```bash
export B9R_ENGINE=docker B9R_RUNTIME=gvisor
b9r create worker --name task-001 --image "$REVIEWED_IMAGE_ID" --stage "$STAGE"
b9r run --worker --name task-001 -- sh -c 'test -r /input && test -r /skills && test -w /work'
b9r rm --worker --name task-001
```

The two staged trees mount read-only at `/input` and `/skills`, without recursive submounts. Copy authorized editable inputs into `/work`, a 16 MiB tmpfs used as the working directory and home. Dependencies can remain read-only in `/input`. Use fixed host-selected commands with `b9r run --worker`; worker jobs don't accept user overrides, `--tty` or `b9r shell`. Worker-specific operations pin the standard local socket and use an empty Docker client configuration and a clean client environment. The workspace has no network, a read-only root, no Linux capabilities, no new privileges, 64 PIDs, 256 MiB memory without extra swap, and one CPU. It uses the host caller's numeric UID/GID and supplies no host credentials. Do not bake credentials into the selected image or staging tree.

## Lifetime and limits

A successful create returns the workspace name. Collect any results you intend to retain through bounded host-controlled streams before removing the workspace. Baibysitter does not construct commits or authorize publication. The coordinator owns job deadlines, output checks, candidate verification and retention. Work in tmpfs is lost on removal.

If create fails, the CLI attempts to clean up only containers marked with that attempt's label. An interrupted or uncertain create can leave an orphan; inspect the reported label on the same daemon before retrying and keep staging until cleanup is confirmed. Use `b9r rm --worker` on a known worker for cancellation or removal and check its result. The profile does not perform crash recovery or sweep shared daemons.

This is not a service for untrusted callers: access to the host Docker daemon is privileged. These constraints do not change the safety of ordinary developer workspaces or authorize a networked worker profile.
