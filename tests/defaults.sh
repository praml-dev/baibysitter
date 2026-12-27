#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
source "$root/lib/defaults.sh"
installer_origin=$(awk -F "'" '/local origin=/ { print $2 }' "$root/install.sh")
test "$installer_origin" = "$B9R_DEFAULT_BAIBYSITTER_GIT_URL"
