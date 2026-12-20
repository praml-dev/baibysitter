#!/usr/bin/env python3
"""Propose verified Sysbox and CLIProxyAPI pin updates; never merges them."""

from __future__ import annotations

import argparse
import base64
import json
import os
import re
import subprocess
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
    match = re.fullmatch(r"v?(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)", value)
    return tuple(map(int, match.groups())) if match else None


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


def read_defaults(path: Path) -> dict[str, str]:
    defaults = {}
    pattern = re.compile(r"^(B9R_DEFAULT_[A-Z0-9_]+)='([^'\n]*)'$", re.M)
    for key, value in pattern.findall(path.read_text(encoding="utf-8")):
        defaults[key] = value
    required = {
        "B9R_DEFAULT_SYSBOX_RELEASE", "B9R_DEFAULT_SYSBOX_DOWNLOAD_BASE",
        "B9R_DEFAULT_SYSBOX_AMD64_SHA256", "B9R_DEFAULT_SYSBOX_ARM64_SHA256",
        "B9R_DEFAULT_CLIPROXY_IMAGE", "B9R_DEFAULT_CLIPROXY_VERSION",
    }
    if not required <= defaults.keys():
        raise UpdateError("lib/defaults.sh is missing required project defaults")
    return defaults


def sysbox_candidate(releases, current: str, download_base: str):
    current_version = version(current)
    if current_version is None:
        raise UpdateError(f"invalid configured Sysbox version: {current}")
    stable = []
    for release in releases:
        tag = release.get("tag_name", "")
        parsed = version(tag)
        if parsed and not release.get("draft") and not release.get("prerelease") and parsed > current_version:
            stable.append((parsed, release))
    if not stable:
        return None
    _, release = max(stable, key=lambda item: item[0])
    tag = release["tag_name"]
    expected_names = {f"sysbox-ce_{tag[1:]}.linux_amd64.deb", f"sysbox-ce_{tag[1:]}.linux_arm64.deb"}
    assets = {asset.get("name"): asset for asset in release.get("assets", [])}
    if not expected_names <= assets.keys():
        return None
    digests = {}
    for name in sorted(expected_names):
        asset = assets[name]
        expected_url = f"{download_base}/{tag}/{name}"
        if asset.get("browser_download_url") != expected_url:
            return None
        digest = asset.get("digest") or ""
        if not re.fullmatch(r"sha256:[0-9a-f]{64}", digest):
            return None
        arch = "amd64" if "_amd64." in name else "arm64"
        digests[arch] = digest.removeprefix("sha256:")
    return {"version": tag[1:], "amd64": digests["amd64"], "arm64": digests["arm64"], "provenance": "GitHub release asset SHA-256 digests"}


def cliproxy_candidate(tags, current: str):
    current_version = version(current)
    if current_version is None:
        raise UpdateError(f"invalid configured CLIProxyAPI version: {current}")
    candidates = []
    for tag in tags:
        name = tag.get("name", "")
        parsed = version(name)
        if not parsed or parsed <= current_version:
            continue
        platforms = {(image.get("os"), image.get("architecture")) for image in tag.get("images", [])}
        if {("linux", "amd64"), ("linux", "arm64")} <= platforms:
            candidates.append((parsed, name))
    return max(candidates)[1] if candidates else None


def fetch_sysbox(defaults):
    url = f"{API}/repos/nestybox/sysbox/releases?per_page=100"
    return sysbox_candidate(request_json(url), defaults["B9R_DEFAULT_SYSBOX_RELEASE"], defaults["B9R_DEFAULT_SYSBOX_DOWNLOAD_BASE"])


def fetch_cliproxy(defaults):
    image = defaults["B9R_DEFAULT_CLIPROXY_IMAGE"]
    hub_path = image.removeprefix("docker.io/")
    if "/" not in hub_path or hub_path.startswith("/"):
        raise UpdateError("CLIProxyAPI image must use a Docker Hub namespace/repository")
    url = f"{DOCKER_API}/{hub_path}/tags?page_size=100"
    tags = []
    seen = set()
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
            if parsed.scheme != "https" or parsed.netloc != "hub.docker.com" or not parsed.path.startswith(f"/v2/repositories/{hub_path}/tags"):
                raise UpdateError("Docker Hub returned an unexpected pagination URL")
        url = next_url
    return cliproxy_candidate(tags, defaults["B9R_DEFAULT_CLIPROXY_VERSION"])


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


def candidate_files(defaults, sysbox, proxy):
    defaults_text = (ROOT / "lib/defaults.sh").read_text(encoding="utf-8")
    if sysbox:
        defaults_text = replace_default(defaults_text, "B9R_DEFAULT_SYSBOX_RELEASE", sysbox["version"])
        defaults_text = replace_default(defaults_text, "B9R_DEFAULT_SYSBOX_AMD64_SHA256", sysbox["amd64"])
        defaults_text = replace_default(defaults_text, "B9R_DEFAULT_SYSBOX_ARM64_SHA256", sysbox["arm64"])
    if proxy:
        defaults_text = replace_default(defaults_text, "B9R_DEFAULT_CLIPROXY_VERSION", proxy)
    files = {"lib/defaults.sh": defaults_text}
    if sysbox:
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
        sysbox = fetch_sysbox(defaults)
        proxy = fetch_cliproxy(defaults)
        candidates = []
        if sysbox:
            candidates.append(("sysbox", candidate_files(defaults, sysbox, None)))
            print(f"Sysbox {sysbox['version']} verified with both GitHub release asset SHA-256 digests")
        else:
            print("Sysbox: no complete newer stable release")
        if proxy:
            candidates.append(("cliproxyapi", candidate_files(defaults, None, proxy)))
            print(f"CLIProxyAPI {proxy} has Linux amd64 and arm64 image entries")
        else:
            print("CLIProxyAPI: no newer stable tag with both supported platforms")
        if not candidates:
            return 0
        token = os.environ.get("GITHUB_TOKEN", "")
        if args.publish and not token:
            raise UpdateError("GITHUB_TOKEN is required to publish candidate PRs")
        plans = [(dependency, files, preflight_dependency(dependency, token)) for dependency, files in candidates]
        for dependency, files, plan in plans:
            publish_dependency(dependency, files, token, args.dry_run, plan)
    except UpdateError as exc:
        print(f"dependency updates: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
