# Automated dependency proposals

The daily **Dependency updates** workflow checks only the configured Sysbox release and CLIProxyAPI image. It opens or updates at most one automation-owned PR per dependency; it never merges or approves one. Scheduled runs may publish. Manual runs default to a non-publishing dry-run; choose `dry_run: false` only when publication is intended.

Sysbox candidates must be a newer stable GitHub release with both exact architecture-specific `.deb` assets and non-empty SHA-256 asset digests from GitHub's release API. The expected download URL is constructed from the tracked base URL and release tag, not trusted from release text. CLIProxyAPI candidates must be newer stable semantic-version tags on the tracked Docker Hub repository, with Linux `amd64` and `arm64` images explicitly listed for that exact tag.

A maintainer must review and merge all proposed changes through normal repository checks. GitHub may withhold `GITHUB_TOKEN`-created PR checks until a maintainer approves the workflow run. To approve, open the bot PR's **Checks** tab and approve the pending run if GitHub presents the approval control; then verify the required checks complete on the PR head. Do not approve the dependency update itself by approving a workflow run. If the repo's policy does not allow those checks to run, keep the PR unmerged and report the blocker; do not broaden credentials or bypass protections.

The first bot-PR check lifecycle is not exercised by local fixtures or the non-publishing dry-run. It remains a maintainer verification item when the first scheduled or explicitly publishing run creates a PR.
