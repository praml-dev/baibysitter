# Automated dependency proposals

## Ownership and migration

The tracked [Renovate configuration](../renovate.json) manages CLIProxyAPI, the socat forwarding image, the BusyBox diagnostic image, the Python Alpine CI fixture and GitHub Actions references. It reads the exact literal assignments in `lib/defaults.sh` through custom regex managers. Docker versioning preserves the Python `-alpine` suffix and minor-only tag precision; production image proposals are restricted to stable numeric tags. The floating Debian 13, Ubuntu 24.04 and Node 24 Dockerfile tags remain under project control and are refreshed by `--pull`. The Ubuntu 24.04 CI runner selection and APT-controlled versions remain outside both bots.

No auto-merge is configured. Renovate limits concurrent PRs to two and opens at most one per hour to avoid flooding the full integration CI. The legacy **Dependency updates** workflow remains responsible for **Sysbox** alone: the release version and the two architecture-specific SHA-256 values must be updated atomically, backed by verified release assets. The Docker entries in `scripts/dependency-sources.json` are marked `"updater": "renovate"`; the legacy publisher skips them but retains the metadata for read-only validation and the adapter for rollback.

### One-time handoff

1. Validate the proposed configuration with the official Renovate CLI before merging. For example, in the checkout (no repository credentials required for extraction):

   ```sh
   npx --yes --package renovate -- renovate-config-validator --strict
   LOG_LEVEL=debug npx --yes --package renovate -- renovate --platform=local --dry-run=extract
   ```

   Use `--dry-run=lookup` to check live upstream candidates if registry/API access is available. The [local platform](https://docs.renovatebot.com/modules/platform/local/) cannot publish branches or PRs.
2. Merge the handoff PR. It disables legacy publication for the four image pins, not the Sysbox checker. Review and close or merge any outstanding legacy image PRs (branches named `automation/dependency-*`, excluding Sysbox) before enabling Renovate; they are not silently modified or closed by the migration. Do not merge this transition unless ready to enable the replacement bot.
3. An owner installs the [Mend-hosted Renovate GitHub App](https://github.com/apps/renovate) for **this repository only**, then reviews its initial proposed updates. No app installation, credentials, or repository-settings changes are performed by this PR. Do not give Renovate ownership of Sysbox yet.
4. Verify the first actual Renovate PR starts the normal CI, passes the exact multi-architecture check below, and edits only the intended pin or action. If Renovate must be rolled back, disable its image managers before reverting the legacy ownership markers (the Python variant requires Renovate's Docker versioning).

### Read-only exact image validation

The PR workflow checks each changed tracked Docker image pin against the exact Docker Hub tag metadata, preserving the existing requirement for `linux/amd64` and `linux/arm64`. It validates the stable tag shape and the Alpine Python variant; a missing tag, missing architecture, unexpected response or failed lookup fails the check. Unchanged pins require no registry requests. It does not download the image layers or make writes. The ordinary integration CI still verifies runtime compatibility. To recheck all four pins locally, run `python3 scripts/dependency-updates.py --check-image-pins /dev/null`.

## Legacy Sysbox updater

The **Dependency updates** workflow checks once daily, with manual dispatch and a non-publishing dry-run (the manual default). Publishing runs only on `main`, uses a serialized job with `contents: write` / `pull-requests: write`, and never merges or approves a PR. PR fixture tests and dry-runs have no write permission. No candidate code is executed with write credentials through `pull_request_target`.

`lib/defaults.sh` is the canonical home for literal pins and their source endpoints. Updater-only source metadata lives in the formatted `scripts/dependency-sources.json`, keyed by dependency ID; the Python checker reads and validates this JSON directly and does not source Bash.

GitHub-release entries configure `repository`, `version_key`, `download_base_key` and architecture-specific asset-name templates and `sha256_key` fields. Every required asset must appear on the newer non-draft, non-prerelease release with the exact constructed official URL and its GitHub `sha256:` asset digest. Both Sysbox `.deb` files are downloaded and hashed against those release-specific digests; bytes are never executed, extracted or installed by the checker. The current pins match the official v0.7.2 asset digests. Missing digests or architecture artifacts do not yield a proposal. Compatibility still requires human review and normal CI.

All pins and integrity metadata for one dependency change together, only in `lib/defaults.sh`. After the checkout/setup split, dependency bumps do not touch `install.sh`: the checkout-only bootstrap embeds only the official Git URL and has its separate consistency check.

## Publication safeguards

At most one open automation-owned PR per dependency is managed, on `automation/dependency-ID`. The checker verifies the author, exact repository/ref/head, bot-only commit history and that the PR changes only that dependency's default assignments. Human-owned branches/PRs, unowned leftover branches, unrelated edits and races are refused. A retained branch can be reused after a merge only when its exact head belongs to a verified merged bot PR; rejected PR branches are not adopted. Reuse starts from current main's defaults and retains the old head as a parent so no force update is needed. Existing PRs are updated without force. The checker can refresh an unchanged, reverified proposal onto a newer `main` while preserving unrelated changes. It never replaces a newer pin or alters an equal version’s artifact metadata during a refresh. Stale workflow/main snapshots are refused before writes; all candidates and publication preflights complete before publication starts. Repeat/no-update runs leave refs and PRs untouched.

GitHub API operations are not a multi-request transaction. A service/permission failure during publication can leave Git objects or a newly created branch without a PR. Such a branch is reported by the failed run and refused on subsequent runs rather than overwritten or silently adopted. A maintainer must investigate it. No arbitrary real bump is needed just to test publication.

## Repository permissions and pending bot checks

In the repository's **Settings → Actions → General → Workflow permissions**, a maintainer must enable **Allow GitHub Actions to create and approve pull requests** for `GITHUB_TOKEN` PR creation. Keep the default token permission at `read`; only the publish job requests the write permissions it needs. Job-level permissions do not override the repository or organization policy.

The first actual bot-PR lifecycle is **not verified** by local fixtures, dry-run, or the human-created implementation PRs. Consult [GitHub's trigger rules](https://docs.github.com/en/actions/how-tos/writing-workflows/choosing-when-your-workflow-runs/triggering-a-workflow). If GitHub presents pending workflow runs for a bot PR, a maintainer must approve those runs and verify all expected checks on the exact bot head. Approving a run is not approval of the dependency change. If no runnable approval path is available or checks do not start, leave the PR unmerged and report the blocker; do not broaden credentials or bypass protections. No automatic check approval, auto-merge or App authorization is included here.
