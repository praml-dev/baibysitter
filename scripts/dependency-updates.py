#!/usr/bin/env python3
"""Propose verified dependency pin updates without merging them."""

from __future__ import annotations

import argparse
import base64
import hashlib
import json
import os
import re
import sys
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
OWNER = "praml-dev"
REPO = "baibysitter"
API = "https://api.github.com"
DOCKER_API = "https://hub.docker.com/v2/repositories"


class UpdateError(Exception):
    pass


def version(value: str) -> tuple[int, ...] | None:
    match = re.fullmatch(r"v?(0|[1-9]\d*)(?:\.(0|[1-9]\d*)){2,}", value)
    if not match:
        return None
    return tuple(int(part) for part in value.removeprefix("v").split("."))


def newer(candidate: tuple[int, ...], current: tuple[int, ...]) -> bool:
    length = max(len(candidate), len(current))
    return candidate + (0,) * (length - len(candidate)) > current + (0,) * (length - len(current))


def request_json(url: str, token: str | None = None):
    headers = {"Accept": "application/vnd.github+json", "User-Agent": "baibysitter-dependency-updates"}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    request = urllib.request.Request(url, headers=headers)
    try:
        with urllib.request.urlopen(request, timeout=20) as response:
            return json.load(response)
    except (OSError, ValueError, urllib.error.URLError) as exc:
        raise UpdateError(f"request failed for {url}: {exc}") from exc


def reject_duplicate_keys(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise UpdateError(f"duplicate JSON key: {key}")
        result[key] = value
    return result


def read_literal_defaults(path: Path):
    # Read canonical pin assignments as text; never source the shell file.
    pairs = re.findall(r"^(B9R_(?:DEFAULT|CI)_[A-Z0-9_]+)='([^'\n]*)'$", path.read_text(encoding="utf-8"), re.M)
    return reject_duplicate_keys(pairs)


def read_defaults(path: Path) -> dict[str, object]:
    defaults = read_literal_defaults(path)
    try:
        sources = json.loads((ROOT / "scripts/dependency-sources.json").read_text(encoding="utf-8"), object_pairs_hook=reject_duplicate_keys)
    except (OSError, json.JSONDecodeError) as exc:
        raise UpdateError(f"invalid dependency source metadata: {exc}") from exc
    defaults["dependency_sources"] = validate_update_config(sources, defaults)
    return defaults


def validate_update_config(sources, defaults):
    if not isinstance(sources, dict) or not sources:
        raise UpdateError("dependency metadata must be a non-empty object keyed by dependency ID")
    result = {"github_releases": [], "docker_images": []}
    for dependency, raw in sources.items():
        if not isinstance(dependency, str) or not re.fullmatch(r"[a-z][a-z0-9-]*", dependency) or not isinstance(raw, dict):
            raise UpdateError(f"invalid dependency metadata for {dependency}")
        config = {"id": dependency, **raw}
        if config.get("type") == "github-release":
            if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", config.get("repository", "")):
                raise UpdateError(f"invalid GitHub repository for {dependency}")
            if any(config.get(key) not in defaults for key in ("version_key", "download_base_key")):
                raise UpdateError(f"invalid GitHub release defaults for {dependency}")
            assets = config.get("assets")
            if not isinstance(assets, dict) or not assets:
                raise UpdateError(f"GitHub dependency {dependency} must configure release assets")
            for artifact in assets.values():
                if not isinstance(artifact, dict) or not artifact.get("name") or artifact.get("sha256_key") not in defaults:
                    raise UpdateError(f"invalid GitHub artifact metadata for {dependency}")
            result["github_releases"].append(config)
        elif config.get("type") == "docker-image":
            if config.get("updater", "legacy") not in ("legacy", "renovate"):
                raise UpdateError(f"invalid Docker updater for {dependency}")
            if config.get("image_key") not in defaults or (config.get("version_key") and config["version_key"] not in defaults):
                raise UpdateError(f"invalid Docker image defaults for {dependency}")
            platforms = config.get("platforms")
            if not isinstance(platforms, list) or not platforms or any(not isinstance(p, str) or not re.fullmatch(r"linux/[a-z0-9_]+", p) for p in platforms):
                raise UpdateError(f"invalid Docker platforms for {dependency}")
            result["docker_images"].append(config)
        else:
            raise UpdateError(f"invalid dependency type for {dependency}")
    return result


def select_newer(items, current: str, tag_key: str):
    current_version = version(current)
    if current_version is None:
        raise UpdateError(f"invalid configured version: {current}")
    candidates = []
    for item in items:
        tag = item.get(tag_key, "")
        parsed = version(tag)
        if parsed and newer(parsed, current_version) and not item.get("draft") and not item.get("prerelease"):
            candidates.append((parsed, item))
    return max(candidates, key=lambda candidate: candidate[0])[1] if candidates else None


def github_candidate(releases, config, defaults):
    current_key = config["version_key"]
    release = select_newer(releases, defaults[current_key], "tag_name")
    if not release:
        return None
    tag = release["tag_name"]
    version_value = tag.removeprefix("v")
    base = defaults[config["download_base_key"]].rstrip("/")
    assets = {asset.get("name"): asset for asset in release.get("assets", [])}
    values = {current_key: version_value}
    artifacts = []
    for architecture, definition in config["assets"].items():
        name = definition["name"].format(version=version_value, tag=tag, architecture=architecture)
        asset = assets.get(name)
        if not asset or asset.get("browser_download_url") != f"{base}/{tag}/{name}":
            return None
        digest = asset.get("digest") or ""
        if not re.fullmatch(r"sha256:[0-9a-f]{64}", digest):
            return None
        values[definition["sha256_key"]] = digest.removeprefix("sha256:")
        artifacts.append({"url": f"{base}/{tag}/{name}", "sha256": digest.removeprefix("sha256:")})
    return {"id": config["id"], "values": values, "version_key": current_key,
            "artifacts": artifacts, "provenance": "GitHub release asset SHA-256 digests (both downloaded and verified)"}


def docker_candidate(tags, config, defaults):
    image_key = config["image_key"]
    image = defaults[image_key]
    version_key = config.get("version_key")
    if version_key:
        repository, current = image, defaults[version_key]
    else:
        if ":" not in image.rsplit("/", 1)[-1]:
            raise UpdateError(f"configured Docker image {image_key} must include a tag or version_key")
        repository, current = image.rsplit(":", 1)
    current_version = version(current)
    if current_version is None:
        raise UpdateError(f"invalid configured version for {image_key}: {current}")
    candidates = []
    required_platforms = set(config.get("platforms", []))
    for item in tags:
        name = item.get("name", "")
        parsed = version(name)
        if not parsed or not newer(parsed, current_version):
            continue
        platforms = {f"{entry.get('os')}/{entry.get('architecture')}" for entry in item.get("images", [])}
        if required_platforms <= platforms:
            candidates.append((parsed, name))
    if not candidates:
        return None
    candidate = max(candidates, key=lambda value: value[0])[1]
    values = {version_key: candidate} if version_key else {image_key: f"{repository}:{candidate}"}
    return {"id": config["id"], "values": values, "version_key": version_key or image_key,
            "provenance": f"Docker Hub tag {candidate} lists {', '.join(sorted(required_platforms))}"}


def github_releases(config):
    repository = config["repository"]
    if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", repository):
        raise UpdateError("invalid configured GitHub release repository")
    result = request_json(f"{API}/repos/{repository}/releases?per_page=100")
    if not isinstance(result, list):
        raise UpdateError(f"unexpected GitHub releases response for {repository}")
    return result


def docker_tags(config, defaults):
    image = defaults[config["image_key"]]
    repository = image if config.get("version_key") else image.rsplit(":", 1)[0]
    match = re.fullmatch(r"docker\.io/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)", repository)
    if not match:
        raise UpdateError(f"configured Docker image {config['image_key']} must use a Docker Hub namespace")
    hub_path = match.group(1)
    url = f"{DOCKER_API}/{hub_path}/tags?page_size=100"
    tags, seen = [], set()
    while url:
        if url in seen:
            raise UpdateError("Docker Hub pagination loop")
        seen.add(url)
        page = request_json(url)
        if not isinstance(page, dict) or not isinstance(page.get("results"), list):
            raise UpdateError("unexpected Docker Hub tag response")
        tags.extend(page["results"])
        next_url = page.get("next")
        if next_url:
            parsed = urllib.parse.urlparse(next_url)
            expected_path = f"/v2/repositories/{hub_path}/tags"
            if parsed.scheme != "https" or parsed.netloc != "hub.docker.com" or parsed.path != expected_path:
                raise UpdateError("Docker Hub returned an unexpected pagination URL")
        url = next_url
    return tags


def verify_artifacts(candidate):
    # Bytes are only hashed, never extracted, installed, sourced or executed.
    for artifact in candidate.get("artifacts", []):
        digest = hashlib.sha256()
        size = 0
        try:
            with urllib.request.urlopen(artifact["url"], timeout=30) as response:
                while chunk := response.read(1024 * 1024):
                    size += len(chunk)
                    if size > 256 * 1024 * 1024:
                        raise UpdateError("release artifact exceeds the download limit")
                    digest.update(chunk)
        except (OSError, urllib.error.URLError) as exc:
            raise UpdateError(f"release artifact download failed: {exc}") from exc
        if not size or digest.hexdigest() != artifact["sha256"]:
            raise UpdateError("release artifact does not match its release-specific SHA-256")


def check_image_pins(defaults, previous):
    """Check exact changed Docker tags, including both required architectures.
    No publication or image download, and unchanged pins cause no network requests.
    """
    for config in defaults["dependency_sources"]["docker_images"]:
        keys = [config["image_key"]]
        if config.get("version_key"):
            keys.append(config["version_key"])
        if all(defaults[key] == previous.get(key) for key in keys):
            continue
        image = defaults[keys[0]]
        if len(keys) == 2:
            repository, tag = image, defaults[keys[1]]
        else:
            if ":" not in image.rsplit("/", 1)[-1]:
                raise UpdateError(f"configured Docker image {keys[0]} must include a tag")
            repository, tag = image.rsplit(":", 1)
        match = re.fullmatch(r"docker\.io/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)", repository)
        if not match:
            raise UpdateError(f"configured Docker image {keys[0]} must use a Docker Hub namespace")
        # Python deliberately tracks the minor-only Alpine variant; production
        # images retain the stable numeric tag policy of the original updater.
        valid = re.fullmatch(r"(0|[1-9]\d*)\.(0|[1-9]\d*)-alpine", tag) if config["id"] == "python" else version(tag)
        if not valid:
            raise UpdateError(f"invalid tag for {config['id']}: {tag}")
        exact = request_json(f"{DOCKER_API}/{match.group(1)}/tags/{urllib.parse.quote(tag, safe='')}")
        if not isinstance(exact, dict) or exact.get("name") != tag or not isinstance(exact.get("images"), list):
            raise UpdateError(f"Docker Hub did not return the exact tag for {config['id']}")
        platforms = {f"{entry.get('os')}/{entry.get('architecture')}" for entry in exact["images"] if isinstance(entry, dict)}
        if not set(config["platforms"]) <= platforms:
            raise UpdateError(f"{repository}:{tag} does not list all required Linux platforms")
        print(f"Verified {repository}:{tag}: {', '.join(config['platforms'])}")


def find_candidates(defaults):
    candidates = []
    for config in defaults["dependency_sources"]["github_releases"]:
        releases = github_releases(config)
        candidate = github_candidate(releases, config, defaults)
        if candidate:
            verify_artifacts(candidate)
            candidates.append(candidate)
    for config in defaults["dependency_sources"]["docker_images"]:
        # Renovate owns these pins after the handoff. The legacy adapter
        # remains available for rollback and fixture tests, but cannot publish them.
        if config.get("updater", "legacy") != "legacy":
            continue
        tags = docker_tags(config, defaults)
        candidate = docker_candidate(tags, config, defaults)
        if candidate:
            key = config.get("version_key") or config["image_key"]
            tag = candidate["values"][key].rsplit(":", 1)[-1]
            image = defaults[config["image_key"]]
            repository = image if config.get("version_key") else image.rsplit(":", 1)[0]
            exact = request_json(f"{DOCKER_API}/{repository.removeprefix('docker.io/')}/tags/{urllib.parse.quote(tag, safe='')}")
            if docker_candidate([exact], config, defaults) != candidate:
                raise UpdateError("exact Docker image tag disappeared or changed during verification")
            candidates.append(candidate)
    return candidates


def replace_default(text: str, key: str, value: str) -> str:
    pattern = re.compile(rf"^{re.escape(key)}='[^'\n]*'$", re.M)
    result, count = pattern.subn(f"{key}='{value}'", text)
    if count != 1:
        raise UpdateError(f"expected exactly one {key} assignment")
    return result


def candidate_files(candidates, defaults_text=None):
    # Only update dependency pins. The checkout-only bootstrap contains no
    # dependency pin and is deliberately never regenerated by this checker.
    if defaults_text is None:
        defaults_text = (ROOT / "lib/defaults.sh").read_text(encoding="utf-8")
    values = {}
    for candidate in candidates:
        for key, value in candidate["values"].items():
            if key in values and values[key] != value:
                raise UpdateError(f"conflicting candidates for {key}")
            if not re.fullmatch(r"B9R_DEFAULT_[A-Z0-9_]+", key) or any(c in value for c in ("'", chr(92), chr(10), chr(13))):
                raise UpdateError("candidate is not a literal project-default assignment")
            values[key] = value
    for key, value in values.items():
        defaults_text = replace_default(defaults_text, key, value)
    return {"lib/defaults.sh": defaults_text}


def api_request(method: str, path: str, token: str, payload=None):
    data = None if payload is None else json.dumps(payload).encode()
    headers = {"Accept": "application/vnd.github+json", "Content-Type": "application/json",
               "User-Agent": "baibysitter-dependency-updates"}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    req = urllib.request.Request(f"{API}{path}", data=data, method=method, headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=20) as response:
            return json.load(response) if response.status != 204 else None
    except urllib.error.HTTPError as exc:
        if exc.code == 404 and method == 'GET' and '/git/ref/heads/automation/dependency-' in path:
            return None
        raise UpdateError(f"GitHub API {method} {path} failed with HTTP {exc.code}") from exc
    except (OSError, ValueError, urllib.error.URLError) as exc:
        raise UpdateError(f"GitHub API {method} {path} failed: {exc}") from exc


BOT = "github-actions[bot]"
DEFAULTS_PATH = "lib/defaults.sh"
REPO_PATH = f"/repos/{OWNER}/{REPO}"


def remote_defaults(sha: str, token: str):
    data = api_request("GET", f"{REPO_PATH}/contents/{DEFAULTS_PATH}?ref={sha}", token)
    if not data or data.get("type") != "file" or data.get("encoding") != "base64":
        raise UpdateError("cannot read project defaults at the exact remote revision")
    return base64.b64decode(data["content"]).decode("utf-8")


def masked_defaults(text: str, keys):
    for key in keys:
        text = replace_default(text, key, "<dependency-pin>")
    return text


def version_from_assignment(text: str, key: str):
    matches = re.findall(rf"^{re.escape(key)}='([^'\n]*)'$", text, re.M)
    if len(matches) != 1:
        raise UpdateError(f"expected exactly one {key} assignment")
    value = matches[0]
    parsed = version(value.rsplit(":", 1)[-1])
    if parsed is None:
        raise UpdateError(f"invalid pinned version for {key}")
    return parsed


def preflight_dependency(candidate, token: str, expected_main: str):
    dependency = candidate["id"]
    branch = f"automation/dependency-{dependency}"
    pulls = api_request("GET", f"{REPO_PATH}/pulls?state=open&head={OWNER}:{urllib.parse.quote(branch)}&base=main", token)
    if not isinstance(pulls, list) or len(pulls) > 1:
        raise UpdateError(f"expected at most one automation PR for {dependency}")
    ref_path = f"{REPO_PATH}/git/ref/heads/{branch}"
    ref = api_request("GET", ref_path, token)
    stale_base = False
    if pulls:
        pr = pulls[0]
        if (pr.get("user", {}).get("login") != BOT or pr.get("user", {}).get("type") != "Bot"
                or pr.get("head", {}).get("ref") != branch
                or pr.get("head", {}).get("repo", {}).get("full_name") != f"{OWNER}/{REPO}"):
            raise UpdateError(f"existing {branch} PR is not automation-owned")
        head = pr["head"]["sha"]
        if not ref or ref.get("object", {}).get("sha") != head:
            raise UpdateError(f"{branch} changed during preflight")
        comparison = api_request("GET", f"{REPO_PATH}/compare/{expected_main}...{head}", token)
        if not comparison or comparison.get("total_commits", 251) > 250:
            raise UpdateError("cannot verify complete bot branch history")
        commits = comparison.get("commits", [])
        if len(commits) != comparison.get("total_commits") or any(
                c.get("author", {}).get("login") != BOT for c in commits):
            raise UpdateError("bot branch contains non-automation or unverifiable commits")
        changed = comparison.get("files", [])
        if any(f.get("filename") != DEFAULTS_PATH or f.get("status") != "modified" for f in changed):
            raise UpdateError("bot PR contains unrelated file changes")
        merge_base = comparison["merge_base_commit"]["sha"]
        stale_base = merge_base != expected_main
        original = remote_defaults(merge_base, token)
        text = remote_defaults(head, token)
        if masked_defaults(original, candidate["values"]) != masked_defaults(text, candidate["values"]):
            raise UpdateError("bot branch contains unrelated project-default edits")
    else:
        head = expected_main
        if ref:
            # GitHub need not delete a bot branch after a squash merge. Reuse
            # only the exact head of a proven merged bot PR, never rejected,
            # abandoned, partially published, or subsequently edited branches.
            closed = api_request("GET", f"{REPO_PATH}/pulls?state=closed&head={OWNER}:{urllib.parse.quote(branch)}&base=main&per_page=100", token)
            head = ref["object"]["sha"]
            owned_merged = [pr for pr in closed if pr.get("merged_at")
                            and pr.get("user", {}).get("login") == BOT
                            and pr.get("user", {}).get("type") == "Bot"
                            and pr.get("head", {}).get("sha") == head
                            and pr.get("head", {}).get("ref") == branch
                            and pr.get("head", {}).get("repo", {}).get("full_name") == f"{OWNER}/{REPO}"]
            if not owned_merged:
                raise UpdateError(f"{branch} exists without an open or matching merged automation PR")
        text = remote_defaults(expected_main, token)

    version_key = candidate["version_key"]
    files = candidate_files([candidate], text)
    target_version = version_from_assignment(files[DEFAULTS_PATH], version_key)
    current_version = version_from_assignment(text, version_key)
    # An unchanged, reverified proposal can be refreshed when main moves.
    # Do not replace an equal pin's artifact metadata or a newer proposal.
    if not newer(target_version, current_version) and not (stale_base and files[DEFAULTS_PATH] == text):
        print(f"{dependency}: existing pin is already current or newer; no writes")
        return None
    if stale_base:
        base_text = remote_defaults(expected_main, token)
        if not newer(target_version, version_from_assignment(base_text, version_key)):
            print(f"{dependency}: main is already current or newer; no writes")
            return None
        files = candidate_files([candidate], base_text)
    source_sha = head if pulls and not stale_base else expected_main
    commit = api_request("GET", f"{REPO_PATH}/git/commits/{source_sha}", token)
    tree = api_request("GET", f"{REPO_PATH}/git/trees/{commit['tree']['sha']}?recursive=1", token)
    if tree.get("truncated"):
        raise UpdateError("cannot verify truncated source tree")
    entries = [e for e in tree["tree"] if e["path"] == DEFAULTS_PATH]
    if len(entries) != 1 or entries[0].get("mode") != "100644" or entries[0].get("type") != "blob":
        raise UpdateError("project defaults must remain a regular tracked file")
    parents = [head] if (pulls and not stale_base) or head == expected_main else [expected_main, head]
    return {"branch": branch, "pulls": pulls, "exists": bool(ref), "base_sha": head,
            "parents": parents, "tree": commit["tree"]["sha"], "files": files, "candidate": candidate}


def publish_dependency(plan, token: str):
    candidate = plan["candidate"]
    dependency, branch = candidate["id"], plan["branch"]
    # Recheck the branch immediately before any write. The ref update below is
    # non-forced: concurrent commits cannot be overwritten by this proposal.
    ref = api_request("GET", f"{REPO_PATH}/git/ref/heads/{branch}", token)
    if (plan["exists"] and (not ref or ref["object"]["sha"] != plan["base_sha"])) or (not plan["exists"] and ref):
        raise UpdateError(f"{branch} changed after preflight")
    contents = plan["files"][DEFAULTS_PATH]
    tree = api_request("POST", f"{REPO_PATH}/git/trees", token, {
        "base_tree": plan["tree"], "tree": [
            {"path": DEFAULTS_PATH, "mode": "100644", "type": "blob", "content": contents}]})
    commit = api_request("POST", f"{REPO_PATH}/git/commits", token, {
        "message": f"Propose {dependency} dependency update",
        "tree": tree["sha"], "parents": plan["parents"]})
    if plan["exists"]:
        api_request("PATCH", f"{REPO_PATH}/git/refs/heads/{branch}", token,
                    {"sha": commit["sha"], "force": False})
    else:
        api_request("POST", f"{REPO_PATH}/git/refs", token,
                    {"ref": f"refs/heads/{branch}", "sha": commit["sha"]})
    if not plan["pulls"]:
        api_request("POST", f"{REPO_PATH}/pulls", token, {
            "title": f"Update {dependency} dependency", "head": branch, "base": "main",
            "body": ("Automated candidate. Review compatibility and CI before merge.\n\n"
                     + candidate["provenance"]
                     + "\n\nIf checks await approval, a maintainer must approve the runs on this exact head.")})
    print(f"Published {dependency} candidate on {branch}")

def main():
    parser = argparse.ArgumentParser()
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--dry-run", action="store_true")
    mode.add_argument("--publish", action="store_true")
    mode.add_argument("--check-image-pins", type=Path, metavar="BASE_DEFAULTS")
    args = parser.parse_args()
    try:
        defaults = read_defaults(ROOT / "lib/defaults.sh")
        if args.check_image_pins is not None:
            check_image_pins(defaults, read_literal_defaults(args.check_image_pins))
            return 0
        candidates = find_candidates(defaults)
        configured = {
            item["id"] for item in defaults["dependency_sources"]["github_releases"] +
            defaults["dependency_sources"]["docker_images"]
            if item.get("updater", "legacy") == "legacy"
        }
        found = {item["id"] for item in candidates}
        for dependency in sorted(configured - found):
            print(f"{dependency}: no complete newer stable candidate")
        for item in candidates:
            candidate_files([item])  # Validate every proposed literal before any publication.
            print(f"{item['id']} candidate: {item['provenance']}")
        if not candidates:
            return 0
        if args.dry_run:
            for item in candidates:
                print(f"DRY RUN: {item['id']} would propose {json.dumps(item['values'], sort_keys=True)}")
            print('No writes; bot branch ownership and check lifecycle are not exercised.')
            return 0
        token = os.environ.get("GITHUB_TOKEN", "")
        if not token:
            raise UpdateError("GITHUB_TOKEN is required to publish candidate PRs")
        expected_main = api_request('GET', f'{REPO_PATH}/git/ref/heads/main', token)['object']['sha']
        if os.environ.get('SOURCE_SHA', expected_main) != expected_main:
            raise UpdateError('main changed since this workflow started; rerun from current main')
        if remote_defaults(expected_main, token) != (ROOT / DEFAULTS_PATH).read_text(encoding='utf-8'):
            raise UpdateError('local project defaults do not match current main; refusing stale proposals')
        plans = [preflight_dependency(item, token, expected_main) for item in candidates]
        if api_request('GET', f'{REPO_PATH}/git/ref/heads/main', token)['object']['sha'] != expected_main:
            raise UpdateError('main changed during preflight; rerun from current main')
        for plan in plans:
            if plan is not None:
                publish_dependency(plan, token)
    except UpdateError as exc:
        print(f"dependency updates: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
