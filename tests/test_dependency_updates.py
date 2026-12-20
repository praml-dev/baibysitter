#!/usr/bin/env python3
import importlib.util
import unittest
from pathlib import Path
from unittest.mock import patch

SCRIPT = Path(__file__).resolve().parents[1] / "scripts/dependency-updates.py"
spec = importlib.util.spec_from_file_location("dependency_updates", SCRIPT)
updates = importlib.util.module_from_spec(spec)
spec.loader.exec_module(updates)


def asset(tag, arch, digest="a" * 64, url=None):
    name = f"sysbox-ce_{tag[1:]}.linux_{arch}.deb"
    return {"name": name, "browser_download_url": url or f"https://github.com/nestybox/sysbox/releases/download/{tag}/{name}",
            "digest": f"sha256:{digest}" if digest else None}


class CandidateTests(unittest.TestCase):
    def test_sysbox_requires_new_release_both_assets_and_sha256(self):
        base = {"tag_name": "v0.7.3", "draft": False, "prerelease": False,
                "assets": [asset("v0.7.3", "amd64"), asset("v0.7.3", "arm64", "b" * 64)]}
        found = updates.sysbox_candidate([base], "0.7.2", "https://github.com/nestybox/sysbox/releases/download")
        self.assertEqual(found["version"], "0.7.3")
        self.assertEqual(found["amd64"], "a" * 64)
        self.assertIsNone(updates.sysbox_candidate([{**base, "assets": base["assets"][:1]}], "0.7.2", "https://github.com/nestybox/sysbox/releases/download"))
        bad = {**base, "assets": [asset("v0.7.3", "amd64", None), asset("v0.7.3", "arm64")]}
        self.assertIsNone(updates.sysbox_candidate([bad], "0.7.2", "https://github.com/nestybox/sysbox/releases/download"))
        self.assertIsNone(updates.sysbox_candidate([{**base, "prerelease": True}], "0.7.2", "https://github.com/nestybox/sysbox/releases/download"))
        self.assertIsNone(updates.sysbox_candidate([base], "0.7.3", "https://github.com/nestybox/sysbox/releases/download"))

    def test_sysbox_rejects_unexpected_asset_origins(self):
        release = {"tag_name": "v0.7.3", "assets": [asset("v0.7.3", "amd64", url="https://attacker.invalid/pkg"), asset("v0.7.3", "arm64")]}
        self.assertIsNone(updates.sysbox_candidate([release], "0.7.2", "https://github.com/nestybox/sysbox/releases/download"))

    def test_cliproxy_requires_exact_tag_and_both_linux_architectures(self):
        tag = {"name": "v8.1.20", "images": [{"os": "linux", "architecture": "amd64"}, {"os": "linux", "architecture": "arm64"}]}
        self.assertEqual(updates.cliproxy_candidate([tag], "v8.1.19"), "v8.1.20")
        self.assertIsNone(updates.cliproxy_candidate([{**tag, "images": tag["images"][:1]}], "v8.1.19"))
        self.assertIsNone(updates.cliproxy_candidate([tag], "v8.1.20"))
        self.assertIsNone(updates.cliproxy_candidate([{**tag, "name": "v8.1.21-rc1"}], "v8.1.19"))

    def test_network_failure_is_not_treated_as_no_update(self):
        with patch.object(updates.urllib.request, "urlopen", side_effect=OSError("offline")):
            with self.assertRaises(updates.UpdateError):
                updates.request_json("https://api.github.com/example")

    def test_docker_hub_pagination_cannot_change_upstream(self):
        defaults = {"B9R_DEFAULT_CLIPROXY_IMAGE": "docker.io/eceasy/cli-proxy-api", "B9R_DEFAULT_CLIPROXY_VERSION": "v8.1.19"}
        with patch.object(updates, "request_json", return_value={"results": [], "next": "https://attacker.invalid/tags"}):
            with self.assertRaises(updates.UpdateError):
                updates.fetch_cliproxy(defaults)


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
