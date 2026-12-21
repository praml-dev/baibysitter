#!/usr/bin/env bash
set -euo pipefail

root=${BASH_SOURCE[0]%/*}
[[ $root != "${BASH_SOURCE[0]}" ]] || root=.
root=$(cd -- "$root/.." && pwd)
source "$root/lib/defaults.sh"

render() {
    cat <<EOF
    # BEGIN GENERATED INSTALLER DEFAULTS (scripts/generate-installer-defaults.sh)
    # Do not edit this block; run the generator or --check in CI.
    local origin='$B9R_DEFAULT_BAIBYSITTER_GIT_URL'
    # END GENERATED INSTALLER DEFAULTS
EOF
}

mode=${1---check}
[[ $# -le 1 && ( $mode == --check || $mode == --write ) ]] || {
    printf 'Usage: %s [--check|--write]\n' "${0##*/}" >&2
    exit 2
}
file="$root/install.sh"
if ! awk '
    /# BEGIN GENERATED INSTALLER DEFAULTS / { if (inside || ++begins != 1) exit 1; inside=1 }
    /# END GENERATED INSTALLER DEFAULTS/ { if (!inside || ++ends != 1) exit 1; inside=0 }
    END { if (inside || begins != 1 || ends != 1) exit 1 }
' "$file"; then
    printf 'b9r: expected exactly one complete generated installer block; refusing to rewrite install.sh\n' >&2
    exit 1
fi
tmp=$(mktemp)
trap 'rm -f -- "$tmp"' EXIT
render >"$tmp"

if [[ $mode == --write ]]; then
    awk -v block="$tmp" '
        /# BEGIN GENERATED INSTALLER DEFAULTS / {
            while ((getline line < block) > 0) print line
            close(block)
            inside=1
            next
        }
        /# END GENERATED INSTALLER DEFAULTS/ { inside=0; next }
        !inside { print }
    ' "$file" >"$file.tmp"
    chmod --reference="$file" "$file.tmp"
    mv -- "$file.tmp" "$file"
    exit 0
fi

actual=$(awk '
    /# BEGIN GENERATED INSTALLER DEFAULTS / { inside=1 }
    inside { print }
    /# END GENERATED INSTALLER DEFAULTS/ { inside=0; found=1 }
    END { if (!found) exit 1 }
' "$file") || {
    printf 'b9r: generated installer block is missing\n' >&2
    exit 1
}
if [[ $actual != "$(<"$tmp")" ]]; then
    printf 'b9r: install.sh generated defaults are stale or hand-edited. Run scripts/generate-installer-defaults.sh --write.\n' >&2
    exit 1
fi
