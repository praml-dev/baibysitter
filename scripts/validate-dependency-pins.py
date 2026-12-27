#!/usr/bin/env python3
"""Read-only validation of changed dependency pins, independent of Renovate."""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import sys
import urllib.parse
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SYSBOX_API = "https://api.github.com/repos/nestybox/sysbox/releases/tags"
SYSBOX_BASE = "https://github.com/nestybox/sysbox/releases/download"
DOCKER_API = "https://hub.docker.com/v2/repositories"
SYSBOX_KEYS = ("B9R_DEFAULT_SYSBOX_RELEASE", "B9R_DEFAULT_SYSBOX_SHA256_PAIR",
               "B9R_DEFAULT_SYSBOX_DOWNLOAD_BASE")
DOCKER_KEYS = (
    ("B9R_DEFAULT_CLIPROXY_IMAGE", "B9R_DEFAULT_CLIPROXY_VERSION"),
    ("B9R_DEFAULT_FORWARD_IMAGE",),
    ("B9R_DEFAULT_DIAG_LEAF_IMAGE",),
    ("B9R_CI_PYTHON_IMAGE",),
)
PLATFORMS = {"linux/amd64", "linux/arm64"}
STABLE_VERSION = r"(0|[1-9]\d*)(\.(0|[1-9]\d*)){2,}"


class ValidationError(Exception):
    pass


def read_pins(path: Path):
    # Parse literal assignments without sourcing candidate shell code.
    pins = {}
    for key, value in re.findall(r"^(B9R_(?:DEFAULT|CI)_[A-Z0-9_]+)='([^'\n]*)'$", path.read_text(), re.M):
        if key in pins:
            raise ValidationError(f"duplicate pin: {key}")
        pins[key] = value
    return pins


def request_json(url: str):
    request = urllib.request.Request(url, headers={"Accept": "application/json",
                                                    "User-Agent": "baibysitter-pin-validation"})
    with urllib.request.urlopen(request, timeout=20) as response:
        return json.load(response)


def verify_download(url: str, expected: str):
    # Only hash the downloaded bytes; never install, extract, source or execute them.
    digest = hashlib.sha256()
    size = 0
    with urllib.request.urlopen(url, timeout=30) as response:
        while chunk := response.read(1024 * 1024):
            size += len(chunk)
            if size > 256 * 1024 * 1024:
                raise ValidationError(f"release asset exceeds download limit: {url}")
            digest.update(chunk)
    if not size or digest.hexdigest() != expected:
        raise ValidationError(f"release asset bytes do not match the SHA-256 pin: {url}")


def verify_sysbox(pins, previous):
    release, pair, base = (pins[key] for key in SYSBOX_KEYS)
    if not re.fullmatch(r"(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)", release):
        raise ValidationError("invalid Sysbox stable release pin")
    if base != SYSBOX_BASE or not re.fullmatch(r"[a-f0-9]{64}:[a-f0-9]{64}", pair):
        raise ValidationError("invalid Sysbox release origin or amd64:arm64 SHA-256 pair")
    if all(pins[key] == previous.get(key) for key in SYSBOX_KEYS):
        return
    tag = f"v{release}"
    exact = request_json(f"{SYSBOX_API}/{tag}")
    if (not isinstance(exact, dict) or exact.get("tag_name") != tag or exact.get("draft") is not False
            or exact.get("prerelease") is not False or not isinstance(exact.get("assets"), list)):
        raise ValidationError(f"missing exact stable GitHub Sysbox release {tag}")
    artifacts = []
    for arch, expected in zip(("amd64", "arm64"), pair.split(":")):
        name = f"sysbox-ce_{release}.linux_{arch}.deb"
        url = f"{SYSBOX_BASE}/{tag}/{name}"
        assets = [asset for asset in exact["assets"] if isinstance(asset, dict) and asset.get("name") == name]
        if len(assets) != 1 or assets[0].get("browser_download_url") != url or assets[0].get("digest") != f"sha256:{expected}":
            raise ValidationError(f"Sysbox {tag} {arch} asset URL or official SHA-256 does not match the pin")
        artifacts.append((url, expected))
    # Verify both official metadata records before downloading either artifact.
    for url, expected in artifacts:
        verify_download(url, expected)
    print(f"Verified Sysbox {tag} official SHA-256 metadata and bytes for amd64 and arm64")


def verify_docker(pins, previous):
    for keys in DOCKER_KEYS:
        image = pins[keys[0]]
        if len(keys) == 2:
            repository, tag = image, pins[keys[1]]
        elif ":" in image.rsplit("/", 1)[-1]:
            repository, tag = image.rsplit(":", 1)
        else:
            raise ValidationError(f"missing Docker tag in {keys[0]}")
        match = re.fullmatch(r"docker\.io/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)", repository)
        if not match:
            raise ValidationError(f"Docker pin must use a Docker Hub namespace: {keys[0]}")
        pattern = r"(0|[1-9]\d*)\.(0|[1-9]\d*)-alpine" if keys[0] == "B9R_CI_PYTHON_IMAGE" else "v?" + STABLE_VERSION
        if not re.fullmatch(pattern, tag):
            raise ValidationError(f"invalid Docker tag for {keys[0]}: {tag}")
        if all(pins[key] == previous.get(key) for key in keys):
            continue
        exact = request_json(f"{DOCKER_API}/{match.group(1)}/tags/{urllib.parse.quote(tag, safe='')}")
        if not isinstance(exact, dict) or exact.get("name") != tag or not isinstance(exact.get("images"), list):
            raise ValidationError(f"Docker Hub did not return the exact tag for {keys[0]}")
        platforms = {f"{entry.get('os')}/{entry.get('architecture')}" for entry in exact["images"] if isinstance(entry, dict)}
        if not PLATFORMS <= platforms:
            raise ValidationError(f"{repository}:{tag} does not list both required Linux platforms")
        print(f"Verified {repository}:{tag}: linux/amd64, linux/arm64")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base-defaults", required=True, type=Path,
                        help="literal pin file at the pull request base; /dev/null checks all pins")
    args = parser.parse_args()
    try:
        pins = read_pins(ROOT / "lib/defaults.sh")
        previous = read_pins(args.base_defaults)
        verify_sysbox(pins, previous)
        verify_docker(pins, previous)
    except (ValidationError, OSError, ValueError, KeyError) as exc:
        print(f"dependency validation: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
