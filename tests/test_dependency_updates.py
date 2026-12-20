#!/usr/bin/env python3
import importlib.util
import unittest
from pathlib import Path
from unittest.mock import patch

SCRIPT = Path(__file__).resolve().parents[1] / "scripts/dependency-updates.py"
spec = importlib.util.spec_from_file_location("dependency_updates", SCRIPT)
updates = importlib.util.module_from_spec(spec)
spec.loader.exec_module(updates)


GITHUB = {
    "id": "sysbox", "repository": "nestybox/sysbox", "version_key": "RELEASE",
    "download_base_key": "BASE", "bootstrap_key": "RELEASE",
    "assets": {arch: {"name": f"sysbox-ce_{{version}}.linux_{arch}.deb", "sha256_key": f"{arch.upper()}_SHA"}
               for arch in ("amd64", "arm64")},
}
DEFAULTS = {"RELEASE": "0.7.2", "BASE": "https://github.com/nestybox/sysbox/releases/download"}


def asset(tag, arch, digest="a" * 64, url=None):
    name = f"sysbox-ce_{tag[1:]}.linux_{arch}.deb"
    return {"name": name, "browser_download_url": url or f"https://github.com/nestybox/sysbox/releases/download/{tag}/{name}",
            "digest": f"sha256:{digest}" if digest else None}


class CandidateTests(unittest.TestCase):
    def test_defaults_configure_only_the_initial_two_sources(self):
        defaults = updates.read_defaults(updates.ROOT / "lib/defaults.sh")
        configured = [item["id"] for item in defaults["B9R_DEFAULT_UPDATE_GITHUB_RELEASES"] +
                      defaults["B9R_DEFAULT_UPDATE_DOCKER_IMAGES"]]
        self.assertEqual(configured, ["sysbox", "cliproxyapi"])

    def test_github_release_needs_all_assets_and_release_digests(self):
        release = {"tag_name": "v0.7.3", "draft": False, "prerelease": False,
                   "assets": [asset("v0.7.3", "amd64"), asset("v0.7.3", "arm64", "b" * 64)]}
        found = updates.github_candidate([release], GITHUB, DEFAULTS)
        self.assertEqual(found["values"], {"RELEASE": "0.7.3", "AMD64_SHA": "a" * 64, "ARM64_SHA": "b" * 64})
        self.assertIsNone(updates.github_candidate([{**release, "assets": release["assets"][:1]}], GITHUB, DEFAULTS))
        bad = {**release, "assets": [asset("v0.7.3", "amd64", None), asset("v0.7.3", "arm64")]}
        self.assertIsNone(updates.github_candidate([bad], GITHUB, DEFAULTS))
        self.assertIsNone(updates.github_candidate([{**release, "prerelease": True}], GITHUB, DEFAULTS))
        self.assertIsNone(updates.github_candidate([release], GITHUB, {**DEFAULTS, "RELEASE": "0.7.3"}))

    def test_github_release_rejects_unexpected_asset_origins(self):
        release = {"tag_name": "v0.7.3", "assets": [asset("v0.7.3", "amd64", url="https://attacker.invalid/pkg"), asset("v0.7.3", "arm64")]}
        self.assertIsNone(updates.github_candidate([release], GITHUB, DEFAULTS))

    def test_docker_versions_are_generic_and_require_configured_platforms(self):
        config = {"id": "cliproxyapi", "image_key": "IMAGE", "version_key": "VERSION", "platforms": ["linux/amd64", "linux/arm64"]}
        tags = [{"name": "v8.1.20", "images": [{"os": "linux", "architecture": "amd64"}, {"os": "linux", "architecture": "arm64"}]}]
        found = updates.docker_candidate(tags, config, {"IMAGE": "docker.io/eceasy/cli-proxy-api", "VERSION": "v8.1.19"})
        self.assertEqual(found["values"], {"VERSION": "v8.1.20"})
        self.assertIsNone(updates.docker_candidate([{**tags[0], "images": tags[0]["images"][:1]}], config, {"IMAGE": "docker.io/eceasy/cli-proxy-api", "VERSION": "v8.1.19"}))
        self.assertIsNone(updates.docker_candidate(tags, config, {"IMAGE": "docker.io/eceasy/cli-proxy-api", "VERSION": "v8.1.20"}))
        self.assertIsNone(updates.docker_candidate([{**tags[0], "name": "v8.1.21-rc1"}], config, {"IMAGE": "docker.io/eceasy/cli-proxy-api", "VERSION": "v8.1.19"}))

    def test_generic_docker_entry_can_update_four_component_tags(self):
        config = {"id": "socat", "image_key": "IMAGE", "platforms": ["linux/amd64", "linux/arm64"]}
        tags = [{"name": "1.8.0.4", "images": [{"os": "linux", "architecture": "amd64"}, {"os": "linux", "architecture": "arm64"}]}]
        candidate = updates.docker_candidate(tags, config, {"IMAGE": "docker.io/alpine/socat:1.8.0.3"})
        self.assertEqual(candidate["values"], {"IMAGE": "docker.io/alpine/socat:1.8.0.4"})

    def test_generic_candidate_rewrites_only_configured_defaults_and_bootstrap(self):
        candidate = {"id": "sysbox", "bootstrap_key": "B9R_DEFAULT_SYSBOX_RELEASE", "values": {
            "B9R_DEFAULT_SYSBOX_RELEASE": "0.7.3", "B9R_DEFAULT_SYSBOX_AMD64_SHA256": "a" * 64,
            "B9R_DEFAULT_SYSBOX_ARM64_SHA256": "b" * 64}}
        files = updates.candidate_files([candidate])
        self.assertIn("bootstrap_sysbox_release='0.7.3'", files["install.sh"])
        self.assertIn("B9R_DEFAULT_SYSBOX_AMD64_SHA256='" + "a" * 64 + "'", files["lib/defaults.sh"])
        image = {"id": "socat", "values": {"B9R_DEFAULT_FORWARD_IMAGE": "docker.io/alpine/socat:1.8.0.4"}}
        image_files = updates.candidate_files([image])
        self.assertNotIn("install.sh", image_files)
        self.assertIn("B9R_DEFAULT_FORWARD_IMAGE='docker.io/alpine/socat:1.8.0.4'", image_files["lib/defaults.sh"])

    def test_network_failure_is_not_treated_as_no_update(self):
        with patch.object(updates.urllib.request, "urlopen", side_effect=OSError("offline")):
            with self.assertRaises(updates.UpdateError):
                updates.request_json("https://api.github.com/example")

    def test_docker_hub_pagination_cannot_change_upstream(self):
        config = {"id": "test", "image_key": "IMAGE", "version_key": "VERSION", "platforms": []}
        defaults = {"IMAGE": "docker.io/eceasy/cli-proxy-api", "VERSION": "v8.1.19"}
        with patch.object(updates, "request_json", return_value={"results": [], "next": "https://attacker.invalid/tags"}):
            with self.assertRaises(updates.UpdateError):
                updates.docker_tags(config, defaults)


class PublicationTests(unittest.TestCase):
    def test_dry_run_never_writes(self):
        calls = []
        def api(method, path, token, payload=None):
            calls.append(method)
            if method == "GET" and "/pulls?" in path:
                return []
            if method == "GET" and "/git/ref/heads/main" in path:
                return {"object": {"sha": "base"}}
            if method == "GET" and "/git/ref/heads/automation/" in path:
                return None
            raise AssertionError((method, path))
        with patch.object(updates, "api_request", side_effect=api):
            updates.publish_dependency("cliproxyapi", {"lib/defaults.sh": "fixture\n"}, "", True)
        self.assertEqual(calls, ["GET", "GET", "GET"])

    def test_existing_human_owned_pr_is_never_updated(self):
        calls = []
        def api(method, path, token, payload=None):
            calls.append(method)
            if "/pulls?" in path:
                return [{"head": {"ref": "automation/dependency-sysbox", "sha": "sha"}, "user": {"login": "maintainer"}}]
            return {"object": {"sha": "sha"}}
        with patch.object(updates, "api_request", side_effect=api):
            with self.assertRaises(updates.UpdateError):
                updates.publish_dependency("sysbox", {"lib/defaults.sh": "fixture\n"}, "token", False)
        self.assertEqual(calls, ["GET", "GET"])

    def test_repeat_run_updates_at_most_once_preserves_executable_mode_and_then_is_noop(self):
        state = {"files": {"install.sh": "old installer\n", "lib/defaults.sh": "old defaults\n"},
                 "modes": {"install.sh": "100755", "lib/defaults.sh": "100644"},
                 "pr": None, "writes": 0, "pending": {}, "tree_modes": {}}
        def api(method, path, token, payload=None):
            if method == "GET" and "/pulls?" in path:
                return [state["pr"]] if state["pr"] else []
            if method == "GET" and path.endswith("/git/ref/heads/main"):
                return {"object": {"sha": "main"}}
            if method == "GET" and "/git/ref/heads/automation/" in path:
                return {"object": {"sha": "bot-head"}} if state["pr"] else None
            if method == "GET" and "/git/commits/" in path:
                return {"tree": {"sha": "candidate-tree" if state["pr"] else "main-tree"}}
            if method == "GET" and "/git/trees/" in path:
                entries = [{"path": name, "type": "blob", "sha": "install-blob" if name == "install.sh" else "defaults-blob", "mode": state["modes"][name]} for name in state["files"]]
                return {"tree": entries}
            if method == "GET" and "/git/blobs/" in path:
                filename = "install.sh" if path.endswith("install-blob") else "lib/defaults.sh"
                return {"content": __import__("base64").b64encode(state["files"][filename].encode()).decode()}
            if method == "POST" and path.endswith("/git/blobs"):
                state["writes"] += 1
                blob_sha = f"blob-{len(state['pending'])}"
                state["pending"][blob_sha] = __import__("base64").b64decode(payload["content"]).decode()
                return {"sha": blob_sha}
            if method == "POST" and path.endswith("/git/trees"):
                state["writes"] += 1
                for entry in payload["tree"]:
                    state["files"][entry["path"]] = state["pending"][entry["sha"]]
                    state["modes"][entry["path"]] = entry["mode"]
                    state["tree_modes"][entry["path"]] = entry["mode"]
                return {"sha": "tree"}
            if method == "POST" and path.endswith("/git/commits"):
                state["writes"] += 1
                return {"sha": "bot-head"}
            if method == "POST" and path.endswith("/git/refs"):
                state["writes"] += 1
                return {}
            if method == "POST" and path.endswith("/pulls"):
                state["writes"] += 1
                state["pr"] = {"head": {"ref": "automation/dependency-sysbox", "sha": "bot-head"}, "user": {"login": "github-actions[bot]"}}
                return {}
            raise AssertionError((method, path, payload))
        with patch.object(updates, "api_request", side_effect=api):
            files = {"install.sh": "generated installer\n", "lib/defaults.sh": "fixture\n"}
            updates.publish_dependency("sysbox", files, "token", False)
            writes = state["writes"]
            updates.publish_dependency("sysbox", files, "token", False)
        self.assertEqual(state["writes"], writes)
        self.assertEqual(state["tree_modes"]["install.sh"], "100755")
        self.assertEqual(state["tree_modes"]["lib/defaults.sh"], "100644")


if __name__ == "__main__":
    unittest.main()
