# Automated dependency proposals

The **Dependency updates** workflow checks once daily, with manual dispatch and a non-publishing dry-run (the manual default). Publishing runs only on `main`, uses a serialized job with `contents: write` / `pull-requests: write`, and never merges or approves a PR. PR fixture tests and dry-runs have no write permission. No candidate code is executed with write credentials through `pull_request_target`.

## Sources and pins

`lib/defaults.sh` is the canonical home for literal pins and their source endpoints. The workflow checks **Sysbox, CLIProxyAPI, the socat forwarding image, and the BusyBox diagnostic image**. The Debian major-version policy and APT-controlled versions stay outside the updater. Updater-only source metadata lives in the formatted `scripts/dependency-sources.json`, keyed by dependency ID; the Python checker reads and validates this JSON directly and does not source Bash.

The checker has generic GitHub-release and Docker Hub-tag adapters. To register another supported dependency, add a keyed entry to `scripts/dependency-sources.json` and its literal default assignment. For example:

```json
"socat": {
  "type": "docker-image",
  "image_key": "B9R_DEFAULT_FORWARD_IMAGE",
  "platforms": ["linux/amd64", "linux/arm64"]
}
```

A Docker source may instead use separate `image_key` and `version_key` defaults, as CLIProxyAPI does. Stable numeric tags with optional `v` and at least three components are supported, including socat's four-component versions. Floating tags, prereleases, equal versions and downgrades are not proposed. Each exact candidate tag is re-read from Docker Hub and must list all configured Linux platforms. Supporting a different registry, release format or artifact provenance requires an explicit adapter change, not guesses about remote metadata.

GitHub-release entries configure `repository`, `version_key`, `download_base_key` and architecture-specific asset-name templates and `sha256_key` fields. Every required asset must appear on the newer non-draft, non-prerelease release with the exact constructed official URL and its GitHub `sha256:` asset digest. Both Sysbox `.deb` files are downloaded and hashed against those release-specific digests; bytes are never executed, extracted or installed by the checker. The current pins match the official v0.7.2 asset digests. Missing digests or architecture artifacts do not yield a proposal. Compatibility still requires human review and normal CI.

All pins and integrity metadata for one dependency change together, only in `lib/defaults.sh`. After the checkout/setup split, dependency bumps do not touch `install.sh`: the checkout-only bootstrap embeds only the official Git URL and has its separate consistency check.

## Publication safeguards

At most one open automation-owned PR per dependency is managed, on `automation/dependency-ID`. The checker verifies the author, exact repository/ref/head, bot-only commit history and that the PR changes only that dependency's default assignments. Human-owned branches/PRs, unowned leftover branches, unrelated edits and races are refused. A retained branch can be reused after a merge only when its exact head belongs to a verified merged bot PR; rejected PR branches are not adopted. Reuse starts from current main's defaults and retains the old head as a parent so no force update is needed. Existing PRs are updated without force. The checker can refresh an unchanged, reverified proposal onto a newer `main` while preserving unrelated changes. It never replaces a newer pin or alters an equal version’s artifact metadata during a refresh. Stale workflow/main snapshots are refused before writes; all candidates and publication preflights complete before publication starts. Repeat/no-update runs leave refs and PRs untouched.

GitHub API operations are not a multi-request transaction. A service/permission failure during publication can leave Git objects or a newly created branch without a PR. Such a branch is reported by the failed run and refused on subsequent runs rather than overwritten or silently adopted. A maintainer must investigate it. No arbitrary real bump is needed just to test publication.

## Repository permissions and pending bot checks

In the repository's **Settings → Actions → General → Workflow permissions**, a maintainer must enable **Allow GitHub Actions to create and approve pull requests** for `GITHUB_TOKEN` PR creation. Keep the default token permission at `read`; only the publish job requests the write permissions it needs. Job-level permissions do not override the repository or organization policy.

The first actual bot-PR lifecycle is **not verified** by local fixtures, dry-run, or the human-created implementation PRs. Consult [GitHub's trigger rules](https://docs.github.com/en/actions/how-tos/writing-workflows/choosing-when-your-workflow-runs/triggering-a-workflow). If GitHub presents pending workflow runs for a bot PR, a maintainer must approve those runs and verify all expected checks on the exact bot head. Approving a run is not approval of the dependency change. If no runnable approval path is available or checks do not start, leave the PR unmerged and report the blocker; do not broaden credentials or bypass protections. No automatic check approval, auto-merge or App authorization is included here.
