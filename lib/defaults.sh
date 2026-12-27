#!/usr/bin/env bash

# Tracked project-owned defaults. Keep operator configuration and APT policy
# out of this file; these values identify upstreams and pinned artifacts.
B9R_DEFAULT_BAIBYSITTER_GIT_URL='https://github.com/praml-dev/baibysitter.git'
# Renovate updates the release and the amd64:arm64 SHA-256 pair together.
B9R_DEFAULT_SYSBOX_RELEASE='0.7.2'
B9R_DEFAULT_SYSBOX_SHA256_PAIR='50cde0e1124c2f028792ca66ab6b3949730ec38768dca1ef93d669802275ddd9:b565c1ae4fbd4df4892e771edf121e4308db5b4699402b45768d00cda52ea2e9'
B9R_DEFAULT_SYSBOX_AMD64_SHA256=${B9R_DEFAULT_SYSBOX_SHA256_PAIR%%:*}
B9R_DEFAULT_SYSBOX_ARM64_SHA256=${B9R_DEFAULT_SYSBOX_SHA256_PAIR#*:}
B9R_DEFAULT_SYSBOX_DOWNLOAD_BASE='https://github.com/nestybox/sysbox/releases/download'
B9R_DEFAULT_CLIPROXY_IMAGE='docker.io/eceasy/cli-proxy-api'
B9R_DEFAULT_CLIPROXY_VERSION='v8.1.39'
B9R_DEFAULT_FORWARD_IMAGE='docker.io/alpine/socat:1.8.1.3'
B9R_DEFAULT_DIAG_LEAF_IMAGE='docker.io/library/busybox:1.37.0'
# Shared test-only image pin; never part of a workspace or proxy installation.
B9R_CI_PYTHON_IMAGE='docker.io/library/python:3.12-alpine'
B9R_DEFAULT_GVISOR_SIGNING_KEY_URL='https://gvisor.dev/archive.key'
B9R_DEFAULT_GVISOR_APT_SOURCE_URL='https://storage.googleapis.com/gvisor/releases'
