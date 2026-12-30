# Workspace images

This directory is the build context for the container images used by Baibysitter workspaces. A directory is a selectable image only when it contains a `Dockerfile`; the other entries below are shared build inputs or workspace configuration.

## What lives here

| Path | Purpose |
| --- | --- |
| [`debian-13/`](debian-13/) | Dockerfile for the default Debian 13 workspace image. |
| [`ubuntu-24.04/`](ubuntu-24.04/) | Dockerfile for the Ubuntu 24.04 workspace image. |
| [`default-rootfs/`](default-rootfs/) | Files shared by the bundled images and copied into the image filesystem. It contains the guest startup and provisioning commands, common system configuration, and the image bootstrap/update hooks. |
| [`default-image-config/`](default-image-config/) | Configuration overlay for the finished workspace image. It is copied to `/` after package installation and image updates. |
| [`default`](default) | The canonical image ID used when setup or diagnostics need the default recipe. Currently this is `debian-13`. |
| [`workspace-compose.yaml`](workspace-compose.yaml) | Compose definition used to create each workspace container. |
| [`workspace.env`](workspace.env) | Environment passed to workspace containers, including proxy settings. |

## Build order

Both bundled Dockerfiles follow the same stages. They differ in their base distribution and any distribution-specific package/account setup.

1. Install the packages needed to build and run the workspace image.
2. Copy `default-rootfs/` into a temporary staging directory and run `b9r-image bootstrap`. Bootstrap installs the shared files into the root filesystem and runs the hooks in `/etc/b9r/image.d/bootstrap/`.
3. Run `b9r-image update`, which dispatches `/etc/b9r/image.d/update/` and refreshes build-time packages and tools.
4. **Copy `default-image-config/` to `/` last, after all package and image update commands.**

The final copy is deliberate. Build-time package downloads and updates must not depend on the workspace's runtime proxy configuration: the proxy is started when a workspace is created, after the image has already been built. The overlay contains the APT proxy configuration for the finished workspace image. Copying it earlier could make build-time APT use a proxy that is not available during the build. Keep `COPY default-image-config/ /` after `b9r-image update` and after any other build steps that install or update packages. Do not add a later `RUN` or `COPY` that changes paths supplied by this overlay.

## Shared root filesystem and hooks

Use `default-rootfs/` for files that should be identical in both bundled distributions. Keep distro-specific base package installation and other distro-specific build steps in the corresponding Dockerfile.

Image hooks are separated by phase under `default-rootfs/etc/b9r/image.d/`:

- `bootstrap/` runs once while the root filesystem overlay is installed.
- `update/` runs in the final image stage to refresh packages and tools.
- `scripts/` holds shared hook implementations. The phase directories use relative symlinks to those scripts where behavior is shared.

Hooks in each phase run in filename order. Keep bootstrap-only work in `bootstrap/`, so it is not repeated during image refresh.

## Adding an image

Add a regular `<image-id>/Dockerfile` directory for a new selectable image. Reuse `default-rootfs/` and `default-image-config/` when their contents apply to the new distribution. Follow the build order above, especially the final placement of `COPY default-image-config/ /`. The image catalog and Dockerfile behavior are described in [the module documentation](../docs/modules.md#workspace-images).
