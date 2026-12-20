# Automated dependency proposals

The **Dependency updates** workflow checks once daily, with manual dispatch and a non-publishing dry-run (the manual default). Publishing runs only on `main`, uses a serialized job with `contents: write` / `pull-requests: write`, and never merges or approves a PR. PR fixture tests and dry-runs have no write permission. No candidate code is executed with write credentials through `pull_request_target`.

## Sources and pins

`lib/defaults.sh` is the canonical pin and source configuration. The initial automatic sources remain **Sysbox and CLIProxyAPI**. The forwarding/socat image is centralized there too, but is not yet enrolled in daily proposals. The Debian major-version policy and APT-controlled versions stay outside the updater.

The checker has generic GitHub-release and Docker Hub-tag adapters. To register another supported dependency, edit only the JSON source data in `B9R_DEFAULT_UPDATE_GITHUB_RELEASES` or `B9R_DEFAULT_UPDATE_DOCKER_IMAGES`, along with its literal default assignment. For example, adding the following Docker entry enrolls the existing forwarding image without changing Python:

```json
{"id":"socat","image_key":"B9R_DEFAULT_FORWARD_IMAGE","platforms":["linux/amd64","linux/arm64"]}
```

A Docker source may instead use separate `image_key` and `version_key` defaults, as CLIProxyAPI does. Stable numeric tags with optional `v` and at least three components are supported, including socat's four-component versions. Floating tags, prereleases, equal versions and downgrades are not proposed. Each exact candidate tag is re-read from Docker Hub and must list all configured Linux platforms. Supporting a different registry, release format or artifact provenance requires an explicit adapter change, not guesses about remote metadata.

GitHub-release entries configure `repository`, `version_key`, `download_base_key` and architecture-specific asset-name templates and `sha256_key` fields. Every required asset must appear on the newer non-draft, non-prerelease release with the exact constructed official URL and its GitHub `sha256:` asset digest. Both Sysbox `.deb` files are downloaded and hashed against those release-specific digests; bytes are never executed, extracted or installed by the checker. The current pins match the official v0.7.2 asset digests. Missing digests or architecture artifacts do not yield a proposal. Compatibility still requires human review and normal CI.

All pins and integrity metadata for one dependency change together, only in `lib/defaults.sh`. After the checkout/setup split, dependency bumps do not touch `install.sh`: the checkout-only bootstrap embeds only the official Git URL and has its separate consistency check.

## Publication safeguards

At most one open automation-owned PR per dependency is managed, on `automation/dependency-ID`. The checker verifies the author, exact repository/ref/head, bot-only commit history and that the PR changes only that dependency's default assignments. Human-owned branches/PRs, unowned leftover branches, unrelated edits and races are refused. A retained branch can be reused after a merge only when its exact head belongs to a verified merged bot PR; rejected PR branches are not adopted. Reuse starts from current main's defaults and retains the old head as a parent so no force update is needed. Existing PRs are updated without force; only newer pins are proposed, including relative to the existing PR head. Unrelated defaults are preserved. Stale workflow/main snapshots are refused before writes; all candidates and publication preflights complete before publication starts. Repeat/no-update runs leave refs and PRs untouched.

GitHub API operations are not a multi-request transaction. A service/permission failure during publication can leave Git objects or a newly created branch without a PR. Such a branch is reported by the failed run and refused on subsequent runs rather than overwritten or silently adopted. A maintainer must investigate it. No arbitrary real bump is needed just to test publication.

## Repository permissions and pending bot checks

The repository settings API was inspected on 2026-12-20: Actions is enabled, default token permissions are `read`, and `can_approve_pull_request_reviews` is **false** (the repository's **Allow GitHub Actions to create and approve pull requests** setting). This is a publication blocker for `GITHUB_TOKEN` PR creation. Job-level write permissions do not authorize changing that repository policy. No setting, token, GitHub App or branch protection was changed for this task. A maintainer/operator must resolve the policy before enabling successful publishing runs.

The first actual bot-PR lifecycle is **not verified** by local fixtures, dry-run, or the human-created implementation PRs. Consult [GitHub's trigger rules](https://docs.github.com/en/actions/how-tos/writing-workflows/choosing-when-your-workflow-runs/triggering-a-workflow). If GitHub presents pending workflow runs for a bot PR, a maintainer must approve those runs and verify all expected checks on the exact bot head. Approving a run is not approval of the dependency change. If no runnable approval path is available or checks do not start, leave the PR unmerged and report the blocker; do not broaden credentials or bypass protections. No automatic check approval, auto-merge or App authorization is included here.
