#!/usr/bin/env python3
import importlib.util
import io
import unittest
from pathlib import Path
from unittest.mock import patch

SCRIPT = Path(__file__).resolve().parents[1] / "scripts/dependency-updates.py"
spec = importlib.util.spec_from_file_location("dependency_updates", SCRIPT)
updates = importlib.util.module_from_spec(spec)
spec.loader.exec_module(updates)


GITHUB = {
    "id": "sysbox", "repository": "nestybox/sysbox", "version_key": "RELEASE",
    "download_base_key": "BASE",
    "assets": {arch: {"name": f"sysbox-ce_{{version}}.linux_{arch}.deb", "sha256_key": f"{arch.upper()}_SHA"}
               for arch in ("amd64", "arm64")},
}
DEFAULTS = {"RELEASE": "0.7.2", "BASE": "https://github.com/nestybox/sysbox/releases/download"}


def asset(tag, arch, digest="a" * 64, url=None):
    name = f"sysbox-ce_{tag[1:]}.linux_{arch}.deb"
    return {"name": name, "browser_download_url": url or f"https://github.com/nestybox/sysbox/releases/download/{tag}/{name}",
            "digest": f"sha256:{digest}" if digest else None}


class CandidateTests(unittest.TestCase):
    def test_defaults_configure_the_supported_sources(self):
        defaults = updates.read_defaults(updates.ROOT / "lib/defaults.sh")
        configured = [item["id"] for item in defaults["dependency_sources"]["github_releases"] +
                      defaults["dependency_sources"]["docker_images"]]
        self.assertEqual(configured, ["sysbox", "cliproxyapi", "socat", "busybox", "python"])
        self.assertEqual(defaults["B9R_DEFAULT_FORWARD_IMAGE"], "docker.io/alpine/socat:1.8.1.3")

    def test_source_metadata_rejects_malformed_and_duplicate_ids(self):
        with self.assertRaises(updates.UpdateError):
            updates.validate_update_config([], {})
        with self.assertRaises(updates.UpdateError):
            updates.json.loads('{"sysbox": {}, "sysbox": {}}', object_pairs_hook=updates.reject_duplicate_keys)
        with self.assertRaises(updates.UpdateError):
            updates.validate_update_config({"bad id": {}}, {})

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

    def test_configured_socat_requires_both_platforms_and_updates_the_forward_image(self):
        defaults = updates.read_defaults(updates.ROOT / "lib/defaults.sh")
        config = next(item for item in defaults["dependency_sources"]["docker_images"] if item["id"] == "socat")
        defaults["dependency_sources"] = {"github_releases": [], "docker_images": [{**config, "updater": "legacy"}]}
        defaults["B9R_DEFAULT_FORWARD_IMAGE"] = "docker.io/alpine/socat:1.8.0.3"
        images = [{"os": "linux", "architecture": arch} for arch in ("amd64", "arm64")]
        tag = {"name": "1.8.1.3", "images": images}
        for image in images:
            self.assertIsNone(updates.docker_candidate([{**tag, "images": [image]}], config, defaults))
        with patch.object(updates, "docker_tags", return_value=[tag]), \
                patch.object(updates, "request_json", return_value=tag) as request:
            candidate, = updates.find_candidates(defaults)
        request.assert_called_once()
        self.assertEqual(request.call_args.args[0].split("/tags/")[0], f"{updates.DOCKER_API}/alpine/socat")
        image = candidate["values"]["B9R_DEFAULT_FORWARD_IMAGE"]
        self.assertRegex(image, r"^docker\.io/alpine/socat:[0-9]+(?:\.[0-9]+){2,}$")
        self.assertEqual(request.call_args.args[0].rsplit("/", 1)[-1], image.rsplit(":", 1)[-1])
        self.assertEqual(candidate["id"], "socat")

    def test_configured_busybox_requires_both_platforms_and_updates_only_the_diag_leaf(self):
        defaults = updates.read_defaults(updates.ROOT / "lib/defaults.sh")
        config = next(item for item in defaults["dependency_sources"]["docker_images"] if item["id"] == "busybox")
        key = "B9R_DEFAULT_DIAG_LEAF_IMAGE"
        self.assertEqual(config["image_key"], key)
        self.assertEqual(config["platforms"], ["linux/amd64", "linux/arm64"])
        self.assertRegex(defaults[key], r"^docker\.io/library/busybox:[0-9]+(?:\.[0-9]+){2,}$")
        defaults["dependency_sources"] = {"github_releases": [], "docker_images": [{**config, "updater": "legacy"}]}
        defaults[key] = "docker.io/library/busybox:1.37.0"
        images = [{"os": "linux", "architecture": arch} for arch in ("amd64", "arm64")]
        tag = {"name": "1.37.1", "images": images}
        for image in images:
            self.assertIsNone(updates.docker_candidate([{**tag, "images": [image]}], config, defaults))
        for name in ("latest", "1.37.2-musl", "1.37.2-rc1", "1.37.0", "1.36.1"):
            self.assertIsNone(updates.docker_candidate([{**tag, "name": name}], config, defaults))
        with patch.object(updates, "request_json", side_effect=[{"results": [tag], "next": None}, tag]) as request:
            candidate, = updates.find_candidates(defaults)
        self.assertEqual([call.args[0] for call in request.call_args_list], [
            f"{updates.DOCKER_API}/library/busybox/tags?page_size=100",
            f"{updates.DOCKER_API}/library/busybox/tags/1.37.1",
        ])
        self.assertEqual(candidate["id"], "busybox")
        self.assertEqual(candidate["version_key"], key)
        self.assertEqual(candidate["values"], {key: "docker.io/library/busybox:1.37.1"})
        original = (updates.ROOT / "lib/defaults.sh").read_text()
        files = updates.candidate_files([candidate], original)
        self.assertEqual(files, {"lib/defaults.sh": updates.replace_default(original, key, candidate["values"][key])})
        with patch.object(updates, "request_json", side_effect=[
            {"results": [tag], "next": None}, {**tag, "images": images[:1]}
        ]):
            with self.assertRaises(updates.UpdateError):
                updates.find_candidates(defaults)

    def test_renovate_pins_are_not_proposed_by_legacy_updater(self):
        defaults = updates.read_defaults(updates.ROOT / "lib/defaults.sh")
        self.assertTrue(all(item["updater"] == "renovate" for item in defaults["dependency_sources"]["docker_images"]))
        defaults["dependency_sources"]["github_releases"] = []
        with patch.object(updates, "request_json", side_effect=AssertionError("legacy updater must not check Renovate pins")):
            self.assertEqual(updates.find_candidates(defaults), [])

    def test_image_pin_checks_only_changed_exact_tags_and_both_architectures(self):
        defaults = updates.read_defaults(updates.ROOT / "lib/defaults.sh")
        baseline = defaults.copy()
        with patch.object(updates, "request_json", side_effect=AssertionError("unchanged pins must not query registries")):
            updates.check_image_pins(defaults, baseline)
        defaults["B9R_CI_PYTHON_IMAGE"] = "docker.io/library/python:3.14-alpine"
        images = [{"os": "linux", "architecture": arch} for arch in ("amd64", "arm64")]
        exact = {"name": "3.14-alpine", "images": images}
        with patch.object(updates, "request_json", return_value=exact) as request:
            updates.check_image_pins(defaults, baseline)
            request.assert_called_once_with(f"{updates.DOCKER_API}/library/python/tags/3.14-alpine")
        for bad in ({"name": "3.15-alpine", "images": images}, {"name": "3.14-alpine", "images": images[:1]}):
            with patch.object(updates, "request_json", return_value=bad):
                with self.assertRaises(updates.UpdateError):
                    updates.check_image_pins(defaults, baseline)
        defaults["B9R_CI_PYTHON_IMAGE"] = "docker.io/library/python:3.14-slim"
        with patch.object(updates, "request_json", side_effect=AssertionError("wrong variant must not generate a lookup")):
            with self.assertRaises(updates.UpdateError):
                updates.check_image_pins(defaults, baseline)

    def test_changed_production_image_pin_needs_both_architectures(self):
        defaults = updates.read_defaults(updates.ROOT / "lib/defaults.sh")
        baseline = defaults.copy()
        defaults["B9R_DEFAULT_CLIPROXY_VERSION"] = "v8.1.40"
        tag = {"name": "v8.1.40", "images": [{"os": "linux", "architecture": "amd64"}]}
        with patch.object(updates, "request_json", return_value=tag) as request:
            with self.assertRaises(updates.UpdateError):
                updates.check_image_pins(defaults, baseline)
            request.assert_called_once_with(f"{updates.DOCKER_API}/eceasy/cli-proxy-api/tags/v8.1.40")

    def test_generic_candidate_never_changes_checkout_only_bootstrap(self):
        candidate = {"id": "sysbox", "values": {
            "B9R_DEFAULT_SYSBOX_RELEASE": "0.7.3", "B9R_DEFAULT_SYSBOX_AMD64_SHA256": "a" * 64,
            "B9R_DEFAULT_SYSBOX_ARM64_SHA256": "b" * 64}}
        files = updates.candidate_files([candidate])
        self.assertNotIn("install.sh", files)
        self.assertIn("B9R_DEFAULT_SYSBOX_AMD64_SHA256='" + "a" * 64 + "'", files["lib/defaults.sh"])
        image = {"id": "socat", "values": {"B9R_DEFAULT_FORWARD_IMAGE": "docker.io/alpine/socat:1.8.0.4"}}
        image_files = updates.candidate_files([image])
        self.assertNotIn("install.sh", image_files)
        self.assertIn("B9R_DEFAULT_FORWARD_IMAGE='docker.io/alpine/socat:1.8.0.4'", image_files["lib/defaults.sh"])

    def test_release_artifact_download_is_hashed_and_bad_digest_rejected(self):
        data = b'fixture deb bytes (not executed)'
        candidate = {"artifacts": [{"url": "https://example.invalid/release.deb",
                                     "sha256": updates.hashlib.sha256(data).hexdigest()}]}
        with patch.object(updates.urllib.request, 'urlopen', return_value=io.BytesIO(data)):
            updates.verify_artifacts(candidate)
        with patch.object(updates.urllib.request, 'urlopen', return_value=io.BytesIO(b'changed')):
            with self.assertRaises(updates.UpdateError):
                updates.verify_artifacts(candidate)

    def test_exact_docker_tag_must_still_exist_with_required_platforms(self):
        defaults = updates.read_defaults(updates.ROOT / 'lib/defaults.sh')
        defaults['dependency_sources'] = {"github_releases": [], "docker_images": [
            {**config, "updater": "legacy"} for config in defaults['dependency_sources']['docker_images'] if config['id'] == 'cliproxyapi']}
        defaults['B9R_DEFAULT_CLIPROXY_VERSION'] = 'v8.1.19'
        tag = {"name": "v8.1.20", "images": [{"os": "linux", "architecture": "amd64"},
                                                   {"os": "linux", "architecture": "arm64"}]}
        with patch.object(updates, 'docker_tags', return_value=[tag]), \
                patch.object(updates, 'request_json', return_value={**tag, 'images': []}):
            with self.assertRaises(updates.UpdateError):
                updates.find_candidates(defaults)

    def test_candidate_cannot_inject_shell_text(self):
        with self.assertRaises(updates.UpdateError):
            updates.candidate_files([{'values': {'B9R_DEFAULT_SYSBOX_RELEASE': "1.0.0'; touch /tmp/nope #"}}])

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


class FakeGitHub:
    """In-memory API: any unexpected route or write fails the test."""
    def __init__(self):
        tracked = (updates.ROOT / "lib/defaults.sh").read_text()
        self.base = updates.replace_default(tracked, "B9R_DEFAULT_SYSBOX_RELEASE", "0.7.2")
        self.merge_base = "main"
        self.old_base = None
        self.head_text = self.base
        self.head = None
        self.pr = None
        self.closed = []
        self.writes = []
        self.pending_text = None
        self.human_commit = False
        self.unrelated_file = False

    def api(self, method, path, token, payload=None):
        suffix = path.removeprefix(updates.REPO_PATH)
        if method == "GET":
            if suffix.startswith("/pulls?state=closed"):
                return self.closed
            if suffix.startswith("/pulls?"):
                return [self.pr] if self.pr else []
            if suffix == "/git/ref/heads/main":
                return {"object": {"sha": "main"}}
            if suffix.startswith("/git/ref/heads/automation/"):
                return {"object": {"sha": self.head}} if self.head else None
            if suffix.startswith("/compare/"):
                return {"total_commits": 1, "commits": [
                    {"author": {"login": "human" if self.human_commit else updates.BOT}}],
                    "files": [{"filename": "b9r" if self.unrelated_file else "lib/defaults.sh", "status": "modified"}],
                    "merge_base_commit": {"sha": self.merge_base}}
            if suffix.startswith("/contents/lib/defaults.sh?ref="):
                import base64
                sha = suffix.split("=")[-1]
                text = {"main": self.base, "old-main": self.old_base, self.head: self.head_text}[sha]
                return {"type": "file", "encoding": "base64",
                        "content": base64.b64encode(text.encode()).decode()}
            if suffix.startswith("/git/commits/"):
                return {"tree": {"sha": "tree"}}
            if suffix.startswith("/git/trees/"):
                return {"truncated": False, "tree": [{"path": "lib/defaults.sh", "mode": "100644", "type": "blob"}]}
            raise AssertionError((method, suffix))
        self.writes.append((method, suffix, payload))
        if method == "POST" and suffix == "/git/trees":
            self.pending_text = payload["tree"][0]["content"]
            return {"sha": "new-tree"}
        if method == "POST" and suffix == "/git/commits":
            return {"sha": "bot-" + str(len(self.writes))}
        if ((method == "POST" and suffix == "/git/refs") or
                (method == "PATCH" and suffix.startswith("/git/refs/heads/automation/"))):
            if method == "PATCH":
                assert payload["force"] is False
            self.head = payload["sha"]
            self.head_text = self.pending_text
            if self.pr:
                self.pr["head"]["sha"] = self.head
            return {}
        if method == "POST" and suffix == "/pulls":
            self.pr = {"user": {"login": updates.BOT, "type": "Bot"},
                       "head": {"ref": payload["head"], "sha": self.head,
                                "repo": {"full_name": "praml-dev/baibysitter"}}}
            return {"html_url": "https://github.com/praml-dev/baibysitter/pull/999"}
        raise AssertionError((method, suffix, payload))


class PublicationTests(unittest.TestCase):
    def setUp(self):
        self.remote = FakeGitHub()
        self.candidate = {"id": "sysbox", "version_key": "B9R_DEFAULT_SYSBOX_RELEASE",
                          "values": {"B9R_DEFAULT_SYSBOX_RELEASE": "0.7.3",
                                     "B9R_DEFAULT_SYSBOX_AMD64_SHA256": "a" * 64,
                                     "B9R_DEFAULT_SYSBOX_ARM64_SHA256": "b" * 64},
                          "provenance": "fixture release digests"}
        self.api = patch.object(updates, "api_request", side_effect=self.remote.api)
        self.api.start()
        self.addCleanup(self.api.stop)

    def plan(self, candidate=None):
        return updates.preflight_dependency(candidate or self.candidate, "token", "main")

    def create(self):
        updates.publish_dependency(self.plan(), "token")

    def test_create_repeat_new_candidate_update_then_noop(self):
        self.create()
        count = len(self.remote.writes)
        self.assertIsNone(self.plan())
        self.assertEqual(count, len(self.remote.writes))
        self.candidate["values"]["B9R_DEFAULT_SYSBOX_RELEASE"] = "0.7.4"
        updates.publish_dependency(self.plan(), "token")
        self.assertEqual(sum(path == "/pulls" for _, path, _ in self.remote.writes), 1)
        self.assertEqual(self.remote.writes[-1][0], "PATCH")
        self.assertIsNone(self.plan())
        self.assertEqual(self.remote.head_text.count("B9R_DEFAULT_SYSBOX_RELEASE='0.7.4'"), 1)

    def test_never_downgrades_a_newer_bot_pr(self):
        self.candidate["values"]["B9R_DEFAULT_SYSBOX_RELEASE"] = "99.0.0"
        self.create()
        self.candidate["values"]["B9R_DEFAULT_SYSBOX_RELEASE"] = "0.7.3"
        self.assertIsNone(self.plan())

    def test_unrelated_defaults_are_preserved(self):
        self.remote.base += "# preserved project note\n"
        self.remote.head_text = self.remote.base
        self.create()
        self.assertEqual(updates.masked_defaults(self.remote.head_text, self.candidate["values"]),
                         updates.masked_defaults(self.remote.base, self.candidate["values"]))

    def test_existing_equal_proposal_refreshes_on_new_main_without_reverting_other_pins(self):
        self.create()
        previous_head = self.remote.head
        self.remote.merge_base = "old-main"
        self.remote.old_base = self.remote.base
        self.remote.base = updates.replace_default(self.remote.base, "B9R_DEFAULT_CLIPROXY_VERSION", "99.0.0")
        plan = self.plan()
        self.assertEqual(plan["parents"], ["main", previous_head])
        updates.publish_dependency(plan, "token")
        self.assertEqual(updates.masked_defaults(self.remote.head_text, self.candidate["values"]),
                         updates.masked_defaults(self.remote.base, self.candidate["values"]))
        self.assertEqual(updates.version_from_assignment(self.remote.head_text, self.candidate["version_key"]),
                         updates.version("0.7.3"))
        self.assertEqual(sum(path == "/pulls" for _, path, _ in self.remote.writes), 1)
        self.remote.merge_base = "main"
        self.assertIsNone(self.plan())

    def test_stale_proposal_does_not_replace_a_newer_bot_or_main_pin(self):
        self.create()
        count = len(self.remote.writes)
        self.remote.merge_base = "old-main"
        self.remote.old_base = self.remote.base
        self.candidate["values"]["B9R_DEFAULT_SYSBOX_RELEASE"] = "0.7.2"
        self.assertIsNone(self.plan())
        self.candidate["values"]["B9R_DEFAULT_SYSBOX_RELEASE"] = "0.7.3"
        self.candidate["values"]["B9R_DEFAULT_SYSBOX_AMD64_SHA256"] = "c" * 64
        self.assertIsNone(self.plan())
        self.candidate["values"]["B9R_DEFAULT_SYSBOX_AMD64_SHA256"] = "a" * 64
        self.remote.base = updates.replace_default(self.remote.base, "B9R_DEFAULT_SYSBOX_RELEASE", "0.7.4")
        self.assertIsNone(self.plan())
        self.assertEqual(len(self.remote.writes), count)

    def test_human_pr_human_commit_unrelated_file_and_unrelated_edits_refuse(self):
        self.create()
        mutations = [
            lambda: self.remote.pr["user"].update(login="human"),
            lambda: setattr(self.remote, "human_commit", True),
            lambda: setattr(self.remote, "unrelated_file", True),
            lambda: setattr(self.remote, "head_text", self.remote.head_text + "# human edit\n"),
        ]
        for mutate in mutations:
            self.remote.pr["user"]["login"] = updates.BOT
            self.remote.human_commit = self.remote.unrelated_file = False
            self.remote.head_text = updates.candidate_files([self.candidate], self.remote.base)["lib/defaults.sh"]
            mutate()
            with self.assertRaises(updates.UpdateError):
                self.plan()
        self.assertEqual(len(self.remote.writes), 4)

    def test_branch_without_automation_pr_is_untouched(self):
        self.remote.head = "human-branch"
        with self.assertRaises(updates.UpdateError):
            self.plan()
        self.assertEqual(self.remote.writes, [])

    def test_reuses_only_exact_merged_bot_branch_without_force(self):
        self.create()
        self.remote.closed = [{**self.remote.pr, 'merged_at': '2026-12-20T00:00:00Z'}]
        self.remote.pr = None
        previous_head = self.remote.head
        self.remote.base = self.remote.head_text + '# later main change\n'
        self.candidate['values']['B9R_DEFAULT_SYSBOX_RELEASE'] = '0.7.4'
        plan = self.plan()
        self.assertEqual(plan['parents'], ['main', previous_head])
        updates.publish_dependency(plan, 'token')
        self.assertTrue(self.remote.head_text.endswith('# later main change\n'))
        self.assertEqual(sum(path == '/pulls' for _, path, _ in self.remote.writes), 2)
        self.assertEqual(self.remote.writes[-2][0], 'PATCH')

    def test_rejected_or_changed_closed_branch_is_not_adopted(self):
        self.create()
        self.remote.closed = [{**self.remote.pr, 'merged_at': None}]
        self.remote.pr = None
        with self.assertRaises(updates.UpdateError):
            self.plan()
        self.remote.closed[0]['merged_at'] = '2026-12-20T00:00:00Z'
        self.remote.head = 'human-change-after-merge'
        with self.assertRaises(updates.UpdateError):
            self.plan()
        self.assertEqual(len(self.remote.writes), 4)

    def test_branch_race_fails_before_writes(self):
        plan = self.plan()
        self.remote.head = "concurrent-branch"
        with self.assertRaises(updates.UpdateError):
            updates.publish_dependency(plan, "token")
        self.assertEqual(self.remote.writes, [])

    def test_network_failure_in_preflight_never_writes(self):
        with patch.object(updates, "remote_defaults", side_effect=updates.UpdateError("offline")):
            with self.assertRaises(updates.UpdateError):
                self.plan()
        self.assertEqual(self.remote.writes, [])

    def test_main_dry_run_and_no_update_do_not_publish(self):
        for candidates in ([], [self.candidate]):
            with patch.object(updates.sys, "argv", ["checker", "--dry-run"]), \
                    patch.object(updates, "find_candidates", return_value=candidates), \
                    patch.object(updates, "api_request", side_effect=AssertionError("dry run must not use the GitHub API")):
                self.assertEqual(updates.main(), 0)
        self.assertEqual(self.remote.writes, [])

    def test_later_dependency_preflight_failure_prevents_all_writes(self):
        with patch.object(updates.sys, 'argv', ['checker', '--publish']), \
                patch.dict(updates.os.environ, {'GITHUB_TOKEN': 'fixture', 'SOURCE_SHA': 'main'}), \
                patch.object(updates, 'find_candidates', return_value=[self.candidate, self.candidate]), \
                patch.object(updates, 'preflight_dependency', side_effect=[self.plan(), updates.UpdateError('second candidate offline')]):
            self.assertEqual(updates.main(), 1)
        self.assertEqual(self.remote.writes, [])

    def test_stale_workflow_defaults_refuse_all_publication(self):
        with patch.object(updates.sys, "argv", ["checker", "--publish"]), \
                patch.dict(updates.os.environ, {"GITHUB_TOKEN": "fixture", "SOURCE_SHA": "stale"}), \
                patch.object(updates, "find_candidates", return_value=[self.candidate]):
            self.assertEqual(updates.main(), 1)
        self.assertEqual(self.remote.writes, [])


if __name__ == "__main__":
    unittest.main()
