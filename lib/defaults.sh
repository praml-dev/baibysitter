#!/usr/bin/env bash

# Tracked project-owned defaults. Keep operator configuration and APT policy
# out of this file; these values identify upstreams and pinned artifacts.
B9R_DEFAULT_BAIBYSITTER_GIT_URL='https://github.com/praml-dev/baibysitter.git'
B9R_DEFAULT_SYSBOX_RELEASE='0.7.2'
B9R_DEFAULT_SYSBOX_DOWNLOAD_BASE='https://github.com/nestybox/sysbox/releases/download'
# SHA-256 values match GitHub's asset digests for the pinned release.
B9R_DEFAULT_SYSBOX_AMD64_SHA256='50cde0e1124c2f028792ca66ab6b3949730ec38768dca1ef93d669802275ddd9'
B9R_DEFAULT_SYSBOX_ARM64_SHA256='b565c1ae4fbd4df4892e771edf121e4308db5b4699402b45768d00cda52ea2e9'
B9R_DEFAULT_CLIPROXY_IMAGE='docker.io/eceasy/cli-proxy-api'
B9R_DEFAULT_CLIPROXY_VERSION='v8.1.33'
B9R_DEFAULT_FORWARD_IMAGE='docker.io/alpine/socat:1.8.1.3'
B9R_DEFAULT_GVISOR_SIGNING_KEY_URL='https://gvisor.dev/archive.key'
B9R_DEFAULT_GVISOR_APT_SOURCE_URL='https://storage.googleapis.com/gvisor/releases'

# Data-driven dependency sources; adding a supported upstream does not require
# editing the checker.
B9R_DEFAULT_UPDATE_GITHUB_RELEASES='[{"id":"sysbox","repository":"nestybox/sysbox","version_key":"B9R_DEFAULT_SYSBOX_RELEASE","download_base_key":"B9R_DEFAULT_SYSBOX_DOWNLOAD_BASE","assets":{"amd64":{"name":"sysbox-ce_{version}.linux_amd64.deb","sha256_key":"B9R_DEFAULT_SYSBOX_AMD64_SHA256"},"arm64":{"name":"sysbox-ce_{version}.linux_arm64.deb","sha256_key":"B9R_DEFAULT_SYSBOX_ARM64_SHA256"}}}]'
B9R_DEFAULT_UPDATE_DOCKER_IMAGES='[{"id":"cliproxyapi","image_key":"B9R_DEFAULT_CLIPROXY_IMAGE","version_key":"B9R_DEFAULT_CLIPROXY_VERSION","platforms":["linux/amd64","linux/arm64"]},{"id":"socat","image_key":"B9R_DEFAULT_FORWARD_IMAGE","platforms":["linux/amd64","linux/arm64"]}]'
