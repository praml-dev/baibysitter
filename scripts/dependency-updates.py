#!/usr/bin/env python3
"""Propose verified Sysbox and CLIProxyAPI pin updates; never merges them."""

from __future__ import annotations

import argparse
import base64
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


def read_defaults(path: Path) -> dict[str, object]:
    defaults = dict(re.compile(r"^(B9R_DEFAULT_[A-Z0-9_]+)='([^'\n]*)'$", re.M).findall(path.read_text(encoding="utf-8")))
    for key in ("B9R_DEFAULT_UPDATE_GITHUB_RELEASES", "B9R_DEFAULT_UPDATE_DOCKER_IMAGES"):
        try:
            config = json.loads(defaults[key])
        except (KeyError, json.JSONDecodeError) as exc:
            raise UpdateError(f"invalid or missing update configuration {key}") from exc
        if not isinstance(config, list):
            raise UpdateError(f"{key} must contain a JSON list")
        defaults[key] = config
    validate_update_config(defaults)
    return defaults


def validate_update_config(defaults):
    seen = set()
    for key in ("B9R_DEFAULT_UPDATE_GITHUB_RELEASES", "B9R_DEFAULT_UPDATE_DOCKER_IMAGES"):
        for config in defaults[key]:
            if not isinstance(config, dict):
                raise UpdateError(f"entries in {key} must be JSON objects")
            dependency = config.get("id", "")
            if not re.fullmatch(r"[a-z][a-z0-9-]*", dependency) or dependency in seen:
                raise UpdateError(f"invalid or duplicate dependency id in {key}: {dependency}")
            seen.add(dependency)
            if key == "B9R_DEFAULT_UPDATE_GITHUB_RELEASES":
                if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", config.get("repository", "")):
                    raise UpdateError(f"invalid GitHub repository for {dependency}")
                required = ("version_key", "download_base_key")
                if not all(config.get(field) in defaults for field in required):
                    raise UpdateError(f"invalid GitHub release defaults for {dependency}")
                assets = config.get("assets")
                if not isinstance(assets, dict) or not assets:
                    raise UpdateError(f"GitHub dependency {dependency} must configure release assets")
                for artifact in assets.values():
                    if not isinstance(artifact, dict) or not artifact.get("name") or artifact.get("sha256_key") not in defaults:
                        raise UpdateError(f"invalid GitHub artifact metadata for {dependency}")
            else:
                if config.get("image_key") not in defaults or (config.get("version_key") and config["version_key"] not in defaults):
                    raise UpdateError(f"invalid Docker image defaults for {dependency}")
                platforms = config.get("platforms")
                if not isinstance(platforms, list) or not platforms or any(not re.fullmatch(r"linux/[a-z0-9_]+", p) for p in platforms):
                    raise UpdateError(f"invalid Docker platforms for {dependency}")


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
    for architecture, definition in config["assets"].items():
        name = definition["name"].format(version=version_value, tag=tag, architecture=architecture)
        asset = assets.get(name)
        if not asset or asset.get("browser_download_url") != f"{base}/{tag}/{name}":
            return None
        digest = asset.get("digest") or ""
        if not re.fullmatch(r"sha256:[0-9a-f]{64}", digest):
            return None
        values[definition["sha256_key"]] = digest.removeprefix("sha256:")
    return {"id": config["id"], "values": values, "bootstrap_key": config.get("bootstrap_key"),
            "provenance": "GitHub release asset SHA-256 digests"}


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
    new_version = candidate.removeprefix("v")
    values = {version_key: candidate} if version_key else {image_key: f"{repository}:{candidate}"}
    return {"id": config["id"], "values": values, "bootstrap_key": config.get("bootstrap_key"),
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
    hub_path = repository.removeprefix("docker.io/")
    if "/" not in hub_path or hub_path.startswith("/"):
        raise UpdateError(f"configured Docker image {config['image_key']} must use a Docker Hub namespace")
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


def find_candidates(defaults):
    candidates = []
    for config in defaults["B9R_DEFAULT_UPDATE_GITHUB_RELEASES"]:
        releases = github_releases(config)
        candidate = github_candidate(releases, config, defaults)
        if candidate:
            candidates.append(candidate)
    for config in defaults["B9R_DEFAULT_UPDATE_DOCKER_IMAGES"]:
        tags = docker_tags(config, defaults)
        candidate = docker_candidate(tags, config, defaults)
        if candidate:
            candidates.append(candidate)
    return candidates


def replace_default(text: str, key: str, value: str) -> str:
    pattern = re.compile(rf"^{re.escape(key)}='[^'\n]*'$", re.M)
    result, count = pattern.subn(f"{key}='{value}'", text)
    if count != 1:
        raise UpdateError(f"expected exactly one {key} assignment")
    return result


def generated_installer(defaults_text: str) -> str:
    values = dict(re.findall(r"^(B9R_DEFAULT_[A-Z0-9_]+)='([^'\n]*)'$", defaults_text, re.M))
    url = values["B9R_DEFAULT_BAIBYSITTER_GIT_URL"]
    release = values["B9R_DEFAULT_SYSBOX_RELEASE"]
    block = (
        "# BEGIN GENERATED INSTALLER DEFAULTS (scripts/generate-installer-defaults.sh)\n"
        "# Do not edit this block; run the generator or --check in CI.\n"
        f"bootstrap_git_url='{url}'\n"
        f"bootstrap_sysbox_release='{release}'\n"
        "# END GENERATED INSTALLER DEFAULTS"
    )
    pattern = re.compile(r"# BEGIN GENERATED INSTALLER DEFAULTS .*?\n.*?# END GENERATED INSTALLER DEFAULTS", re.S)
    updated, count = pattern.subn(lambda _: block, (ROOT / "install.sh").read_text(encoding="utf-8"))
    if count != 1:
        raise UpdateError("install.sh does not contain exactly one generated defaults block")
    return updated


def candidate_files(candidates):
    defaults_text = (ROOT / "lib/defaults.sh").read_text(encoding="utf-8")
    values = {}
    bootstrap_changed = False
    for candidate in candidates:
        for key, value in candidate["values"].items():
            if key in values and values[key] != value:
                raise UpdateError(f"conflicting candidates for {key}")
            values[key] = value
        if candidate.get("bootstrap_key") in candidate["values"]:
            bootstrap_changed = True
    for key, value in values.items():
        defaults_text = replace_default(defaults_text, key, value)
    files = {"lib/defaults.sh": defaults_text}
    if bootstrap_changed:
        files["install.sh"] = generated_installer(defaults_text)
    return files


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
        if exc.code == 404:
            return None
        raise UpdateError(f"GitHub API {method} {path} failed with HTTP {exc.code}") from exc
    except (OSError, ValueError, urllib.error.URLError) as exc:
        raise UpdateError(f"GitHub API {method} {path} failed: {exc}") from exc


def preflight_dependency(dependency: str, token: str):
    branch = f"automation/dependency-{dependency}"
    path = f"/repos/{OWNER}/{REPO}"
    pulls = api_request("GET", f"{path}/pulls?state=open&head={OWNER}:{urllib.parse.quote(branch)}&base=main", token)
    if not isinstance(pulls, list):
        raise UpdateError("unexpected pull request listing response")
    if len(pulls) > 1:
        raise UpdateError(f"more than one open PR exists for {branch}; refusing publication")
    ref = api_request("GET", f"{path}/git/ref/heads/{urllib.parse.quote(branch, safe='/')}", token)
    if pulls:
        pr = pulls[0]
        if pr.get("head", {}).get("ref") != branch or pr.get("user", {}).get("login") not in {"github-actions[bot]", "github-actions"}:
            raise UpdateError(f"existing {branch} PR is not automation-owned; refusing to alter it")
        if not ref or ref.get("object", {}).get("sha") != pr.get("head", {}).get("sha"):
            raise UpdateError(f"existing {branch} PR head does not match its branch")
        base_sha = pr["head"]["sha"]
    else:
        if ref:
            raise UpdateError(f"branch {branch} exists without an automation-owned PR; refusing to alter it")
        base_sha = api_request("GET", f"{path}/git/ref/heads/main", token)["object"]["sha"]
    return {"branch": branch, "pulls": pulls, "base_sha": base_sha}


def publish_dependency(dependency: str, files: dict[str, str], token: str, dry_run: bool, plan=None):
    plan = plan or preflight_dependency(dependency, token)
    branch = plan["branch"]
    path = f"/repos/{OWNER}/{REPO}"
    pulls = plan["pulls"]
    base_sha = plan["base_sha"]
    if dry_run:
        print(f"DRY RUN: {dependency} would update {', '.join(sorted(files))}; existing PR: {bool(pulls)}")
        return

    commit = api_request("GET", f"{path}/git/commits/{base_sha}", token)
    base_tree = commit["tree"]["sha"]
    tree_data = api_request("GET", f"{path}/git/trees/{base_tree}?recursive=1", token)
    paths = {entry["path"]: entry for entry in tree_data.get("tree", [])}
    unchanged = True
    for filename, contents in files.items():
        entry = paths.get(filename)
        if not entry or entry.get("type") != "blob":
            unchanged = False
            break
        blob = api_request("GET", f"{path}/git/blobs/{entry['sha']}", token)
        if base64.b64decode(blob.get("content", "")).decode() != contents:
            unchanged = False
            break
    if unchanged:
        print(f"No changes for {dependency}; existing candidate is unchanged")
        return
    tree_entries = []
    for filename, contents in sorted(files.items()):
        blob = api_request("POST", f"{path}/git/blobs", token,
                           {"content": base64.b64encode(contents.encode()).decode(), "encoding": "base64"})
        mode = paths.get(filename, {}).get("mode", "100644")
        tree_entries.append({"path": filename, "mode": mode, "type": "blob", "sha": blob["sha"]})
    tree = api_request("POST", f"{path}/git/trees", token, {"base_tree": base_tree, "tree": tree_entries})
    new_commit = api_request("POST", f"{path}/git/commits", token, {
        "message": f"Propose {dependency} dependency update", "tree": tree["sha"], "parents": [base_sha],
    })
    if pulls:
        api_request("PATCH", f"{path}/git/refs/heads/{urllib.parse.quote(branch, safe='/')}", token,
                    {"sha": new_commit["sha"], "force": False})
    else:
        api_request("POST", f"{path}/git/refs", token, {"ref": f"refs/heads/{branch}", "sha": new_commit["sha"]})
        api_request("POST", f"{path}/pulls", token, {
            "title": f"Update {dependency} dependency", "head": branch, "base": "main",
            "body": "Automated candidate from the daily dependency check. Review compatibility and CI before merge.",
        })
    print(f"Published {dependency} candidate PR branch {branch}")


def main():
    parser = argparse.ArgumentParser()
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--dry-run", action="store_true")
    mode.add_argument("--publish", action="store_true")
    args = parser.parse_args()
    defaults = read_defaults(ROOT / "lib/defaults.sh")
    try:
        candidates = find_candidates(defaults)
        configured = {
            item["id"] for item in defaults["B9R_DEFAULT_UPDATE_GITHUB_RELEASES"] +
            defaults["B9R_DEFAULT_UPDATE_DOCKER_IMAGES"]
        }
        found = {item["id"] for item in candidates}
        for dependency in sorted(configured - found):
            print(f"{dependency}: no complete newer stable candidate")
        files_by_dependency = {item["id"]: candidate_files([item]) for item in candidates}
        for item in candidates:
            print(f"{item['id']} candidate: {item['provenance']}")
        if not candidates:
            return 0
        token = os.environ.get("GITHUB_TOKEN", "")
        if args.publish and not token:
            raise UpdateError("GITHUB_TOKEN is required to publish candidate PRs")
        plans = [(dependency, files, preflight_dependency(dependency, token))
                 for dependency, files in ((item["id"], files_by_dependency[item["id"]]) for item in candidates)]
        for dependency, files, plan in plans:
            publish_dependency(dependency, files, token, args.dry_run, plan)
    except UpdateError as exc:
        print(f"dependency updates: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
