#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
cp -a "$root/lib" "$root/install.sh" "$root/scripts" "$fixture/"
script="$fixture/scripts/generate-installer-defaults.sh"

source "$fixture/lib/defaults.sh"
bash "$script" --check
bash "$script" --write
cp "$fixture/install.sh" "$fixture/first"
bash "$script" --write
cmp "$fixture/first" "$fixture/install.sh"

sed -i "s/bootstrap_sysbox_release='$B9R_DEFAULT_SYSBOX_RELEASE'/bootstrap_sysbox_release='0.0.0'/" "$fixture/install.sh"
if bash "$script" --check >"$fixture/check-output" 2>&1; then
    printf 'stale generated installer block was accepted\n' >&2
    exit 1
fi
grep -q 'stale or hand-edited' "$fixture/check-output"
bash "$script" --write
bash "$script" --check
