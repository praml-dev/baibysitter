# Automated dependency proposals

[Renovate](../renovate.json) is the sole dependency proposal bot. It manages Sysbox, CLIProxyAPI, the socat forwarding image, the BusyBox diagnostic image, the Python Alpine CI fixture, NVM release and GitHub Actions references. It reads the exact literal assignments in `lib/defaults.sh` and the NVM version in `images/default-rootfs/etc/b9r/image.d/scripts/25-node` through custom regex managers. Docker versioning preserves the Python `-alpine` suffix and minor-only tag precision; production image proposals are restricted to stable numeric tags. The floating Debian 13 and Ubuntu 24.04 Dockerfile tags remain under project control and are refreshed by `--pull`. Renovate tracks the NVM release in `25-node`; the Node 24 major stays a project policy, with its newest patch release selected by NVM during image refresh. The Ubuntu 24.04 CI runner selection and APT-controlled versions remain outside Renovate.

No auto-merge is configured. Renovate limits concurrent PRs to two and opens at most one per hour to avoid flooding the full integration CI. The previous scheduled discovery and publishing workflow is removed, with no custom bot or publisher left.

## Sysbox version and SHA-256 pair

The Renovate custom datasource reads the official GitHub releases API. A stable release is eligible only when it has **both** exact release-specific `sysbox-ce_<version>.linux_<arch>.deb` assets, their official GitHub download URLs and valid SHA-256 digest metadata for amd64 and arm64. The datasource returns the release version plus one digest value with the format `amd64SHA256:arm64SHA256`. Renovate rewrites the release and the paired digest together in one dependency update; the installer derives the individual architecture-specific hashes from the pair. Already pinned release digests are not updated independently.

This avoids downloading old or new release packages merely to discover an update. The independent PR validation checks the exact new release and both official SHA-256 fields first, then downloads and hashes both assets only when a Sysbox pin changes. Bytes are not installed, extracted, sourced or executed by the validator; the installer continues its own checksum verification. Missing or incorrect digests, missing/duplicate assets, unexpected download URLs, draft/prerelease status, byte mismatches and invalid response data all fail validation.

## Image pin validation

The PR workflow also verifies each changed tracked Docker image pin against the exact Docker Hub tag metadata, preserving the requirement for `linux/amd64` and `linux/arm64`. It validates the stable tag shape and the Alpine Python variant; a missing tag, missing architecture, unexpected response or failed lookup fails the check. Unchanged pins require no network requests. Docker image layers are not downloaded by the pin validator. The ordinary integration CI still verifies runtime compatibility.

The **Dependency updates** workflow is now read-only and runs only on pull requests: local fixture tests and independent exact pin validation. It does not discover newer releases, create branches, publish PRs or require write credentials. To recheck all current pins locally, run `python3 scripts/validate-dependency-pins.py --base-defaults /dev/null` (this downloads and hashes both official Sysbox assets).

## One-time handoff

1. Validate the proposed configuration with the official Renovate CLI before merging. For example, in the checkout (no repository credentials required for extraction):

   ```sh
   npx --yes --package renovate -- renovate-config-validator --strict
   LOG_LEVEL=debug npx --yes --package renovate -- renovate --platform=local --dry-run=extract
   ```

   Use `--dry-run=lookup` to check live upstream candidates if registry/API access is available. The [local platform](https://docs.renovatebot.com/modules/platform/local/) cannot publish branches or PRs. For the Sysbox lookup, the version and two SHA-256s are one update, not independently grouped proposals.
2. Merge the handoff PR, which removes the previous updater and stops its scheduled publication. Review and close or merge any outstanding legacy dependency PRs (branches named `automation/dependency-*`) before enabling Renovate; they are not silently modified or closed by the migration. Be ready to enable the replacement bot when merging.
3. An owner installs the [Mend-hosted Renovate GitHub App](https://github.com/apps/renovate) for **this repository only**, then reviews its initial proposed updates. No app installation, credentials, or repository-settings changes are performed by this PR.
4. Verify the first actual Renovate PR starts normal CI, passes the exact pin validation and changes only the intended dependency or action. In particular, review the first Sysbox release proposal to verify its version and both digests are updated in the same commit, rather than treating a passing bot configuration check as approval to merge.
