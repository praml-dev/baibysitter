#!/usr/bin/env python3
import importlib.util
import io
import unittest
from pathlib import Path
from unittest.mock import patch

SCRIPT = Path(__file__).resolve().parents[1] / "scripts/validate-dependency-pins.py"
spec = importlib.util.spec_from_file_location("validate_dependency_pins", SCRIPT)
validator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(validator)

AMD, ARM = "a" * 64, "b" * 64
VERSION = "0.7.3"
TAG = f"v{VERSION}"


def release_asset(arch, digest):
    name = f"sysbox-ce_{VERSION}.linux_{arch}.deb"
    return {"name": name, "browser_download_url": f"{validator.SYSBOX_BASE}/{TAG}/{name}",
            "digest": f"sha256:{digest}"}


def release_fixture():
    return {"tag_name": TAG, "draft": False, "prerelease": False,
            "assets": [release_asset("amd64", AMD), release_asset("arm64", ARM)]}


class DependencyPinsTests(unittest.TestCase):
    def setUp(self):
        # Keep the baseline independent of dependency updates in lib/defaults.sh.
        self.base = {
            "B9R_DEFAULT_SYSBOX_RELEASE": "0.7.2",
            "B9R_DEFAULT_SYSBOX_SHA256_PAIR": f"{'0' * 64}:{'1' * 64}",
            "B9R_DEFAULT_SYSBOX_DOWNLOAD_BASE": validator.SYSBOX_BASE,
            "B9R_DEFAULT_CLIPROXY_IMAGE": "docker.io/eceasy/cli-proxy-api",
            "B9R_DEFAULT_CLIPROXY_VERSION": "v8.1.39",
            "B9R_DEFAULT_FORWARD_IMAGE": "docker.io/alpine/socat:1.8.1.3",
            "B9R_DEFAULT_DIAG_LEAF_IMAGE": "docker.io/library/busybox:1.37.0",
            "B9R_CI_PYTHON_IMAGE": "docker.io/library/python:3.12-alpine",
        }
        self.pins = dict(self.base)

    def test_unchanged_pins_do_not_call_upstream(self):
        with patch.object(validator, "request_json", side_effect=AssertionError("unexpected network request")):
            validator.verify_sysbox(self.pins, self.base)
            validator.verify_docker(self.pins, self.base)

    def new_sysbox(self):
        self.pins["B9R_DEFAULT_SYSBOX_RELEASE"] = VERSION
        self.pins["B9R_DEFAULT_SYSBOX_SHA256_PAIR"] = f"{AMD}:{ARM}"

    def test_sysbox_exact_release_and_both_official_digests_and_bytes(self):
        self.new_sysbox()
        with patch.object(validator, "request_json", return_value=release_fixture()) as request, \
                patch.object(validator, "verify_download") as download:
            validator.verify_sysbox(self.pins, self.base)
        request.assert_called_once_with(f"{validator.SYSBOX_API}/{TAG}")
        self.assertEqual([call.args for call in download.call_args_list],
                         [(asset["browser_download_url"], asset["digest"][7:]) for asset in release_fixture()["assets"]])

    def test_sysbox_stale_or_partial_digest_pair_is_rejected(self):
        self.new_sysbox()
        for pair in (f"{AMD}:{'c' * 64}", f"{'c' * 64}:{ARM}", f"{ARM}:{AMD}", AMD):
            with self.subTest(pair=pair), patch.object(validator, "request_json", return_value=release_fixture()), \
                    patch.object(validator, "verify_download") as download:
                self.pins["B9R_DEFAULT_SYSBOX_SHA256_PAIR"] = pair
                with self.assertRaises(validator.ValidationError):
                    validator.verify_sysbox(self.pins, self.base)
                download.assert_not_called()

    def test_sysbox_rejects_missing_duplicate_or_malformed_assets(self):
        self.new_sysbox()
        for assets in (
            release_fixture()["assets"][:1],
            release_fixture()["assets"][1:],
            release_fixture()["assets"] + [release_asset("amd64", AMD)],
            [release_asset("amd64", AMD), {**release_asset("arm64", ARM), "digest": None}],
            [release_asset("amd64", AMD), {**release_asset("arm64", ARM), "browser_download_url": "https://example.invalid/x"}],
        ):
            with self.subTest(assets=assets), patch.object(validator, "request_json", return_value={**release_fixture(), "assets": assets}), \
                    patch.object(validator, "verify_download") as download:
                with self.assertRaises(validator.ValidationError):
                    validator.verify_sysbox(self.pins, self.base)
                download.assert_not_called()

    def test_sysbox_rejects_draft_prerelease_and_wrong_release(self):
        self.new_sysbox()
        for change in ({"tag_name": "v0.7.4"}, {"draft": True}, {"prerelease": True}):
            with self.subTest(change=change), patch.object(validator, "request_json", return_value={**release_fixture(), **change}):
                with self.assertRaises(validator.ValidationError):
                    validator.verify_sysbox(self.pins, self.base)

    def test_sysbox_rejects_unexpected_release_origin(self):
        self.pins["B9R_DEFAULT_SYSBOX_DOWNLOAD_BASE"] = "https://example.invalid"
        with patch.object(validator, "request_json", side_effect=AssertionError("unexpected network request")):
            with self.assertRaises(validator.ValidationError):
                validator.verify_sysbox(self.pins, self.base)

    def test_download_hash_checks_actual_bytes(self):
        data = b"fixture package bytes"
        expected = validator.hashlib.sha256(data).hexdigest()
        with patch.object(validator.urllib.request, "urlopen", return_value=io.BytesIO(data)):
            validator.verify_download("https://example.invalid/test.deb", expected)
        for invalid in (b"tampered bytes", b""):
            with patch.object(validator.urllib.request, "urlopen", return_value=io.BytesIO(invalid)):
                with self.assertRaises(validator.ValidationError):
                    validator.verify_download("https://example.invalid/test.deb", expected)

    def test_changed_docker_pin_checks_exact_tag_and_both_architectures(self):
        self.pins["B9R_DEFAULT_CLIPROXY_VERSION"] = "v8.1.40"
        tag = {"name": "v8.1.40", "images": [{"os": "linux", "architecture": arch}
                                            for arch in ("amd64", "arm64")]}
        with patch.object(validator, "request_json", return_value=tag) as request:
            validator.verify_docker(self.pins, self.base)
        request.assert_called_once_with(f"{validator.DOCKER_API}/eceasy/cli-proxy-api/tags/v8.1.40")
        for bad in ({**tag, "images": tag["images"][:1]}, {**tag, "images": tag["images"][1:]}, {**tag, "name": "v8.1.39"}):
            with patch.object(validator, "request_json", return_value=bad):
                with self.assertRaises(validator.ValidationError):
                    validator.verify_docker(self.pins, self.base)

    def test_python_alpine_minor_pin(self):
        self.pins["B9R_CI_PYTHON_IMAGE"] = "docker.io/library/python:3.15-alpine"
        tag = {"name": "3.15-alpine", "images": [{"os": "linux", "architecture": arch}
                                              for arch in ("amd64", "arm64")]}
        with patch.object(validator, "request_json", return_value=tag) as request:
            validator.verify_docker(self.pins, self.base)
        request.assert_called_once_with(f"{validator.DOCKER_API}/library/python/tags/3.15-alpine")
        for bad in ("3.15-slim", "3.15.0-alpine"):
            self.pins["B9R_CI_PYTHON_IMAGE"] = f"docker.io/library/python:{bad}"
            with patch.object(validator, "request_json", side_effect=AssertionError("invalid tag must not be queried")):
                with self.assertRaises(validator.ValidationError):
                    validator.verify_docker(self.pins, self.base)

    def test_production_image_tag_and_origin_policy(self):
        for bad in ("docker.io/alpine/socat:latest", "docker.io/alpine/socat:1.9.0-rc1", "example.invalid/alpine/socat:1.9.0"):
            self.pins["B9R_DEFAULT_FORWARD_IMAGE"] = bad
            with patch.object(validator, "request_json", side_effect=AssertionError("invalid tag must not be queried")):
                with self.assertRaises(validator.ValidationError):
                    validator.verify_docker(self.pins, self.base)


if __name__ == "__main__":
    unittest.main()
