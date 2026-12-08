#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
checkout="$scratch/install dir"
mkdir -p "$checkout" "$scratch/bin" "$scratch/caller"
cp -a "$root/b9r" "$root/lib" "$root/images" "$root/modules" "$root/.gitignore" "$checkout/"
export PATH="$scratch/bin:$PATH"
export MOCK_CALLS="$scratch/docker.calls"
export MOCK_ID=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
unset B9R_ENGINE B9R_RUNTIME
cat >"$scratch/bin/docker" <<'STUB'
#!/usr/bin/env bash
set -eu
printf '%s\n' "$*" >>"$MOCK_CALLS"
case "$1" in
    info) printf 'sysbox-runc\nrunsc\n' ;;
    build) cat >/dev/null; printf 'sha256:%s\n' "$MOCK_ID" ;;
    create) printf '%s\n' "$MOCK_ID" ;;
    start) [[ ${MOCK_FAIL_START-} != 1 ]] ;;
    exec) [[ $2 == "$MOCK_ID" && $3 == docker && $4 == info ]] ;;
    rm) [[ $2 == --force && $3 == "$MOCK_ID" ]] ;;
    logs) : ;;
    *) exit 99 ;;
esac
STUB
chmod +x "$scratch/bin/docker"

cli="$checkout/b9r"
config="$checkout/config.sh"
ln -s "$cli" "$scratch/bin/b9r"
cd "$scratch/caller"
b9r help | grep -Fxq '  setup'
b9r setup help | grep -q -- '--component'
b9r setup --list >setup-items
test ! -s setup-items
test ! -e "$MOCK_CALLS"
b9r setup --status >status
for component in docker podman sysbox gvisor; do grep -q "^$component:" status; done
test ! -e "$config"
git -C "$checkout" init -q
git -C "$checkout" check-ignore config.sh

if MOCK_FAIL_START=1 b9r setup --check >failure 2>&1; then
    printf 'A failed start was reported as ready.\n' >&2
    exit 1
fi
grep -q 'workspace smoke test failed' failure
test ! -e "$config"
grep -Fxq "rm --force $MOCK_ID" "$MOCK_CALLS"

: >"$MOCK_CALLS"
b9r setup --check
test -f "$config"
test ! -e config.sh
grep -Eq '^create --name b9r-setup-.* --runtime sysbox-runc ' "$MOCK_CALLS"
grep -Fxq "exec $MOCK_ID docker info" "$MOCK_CALLS"
grep -Fxq "rm --force $MOCK_ID" "$MOCK_CALLS"
(
    export B9R_ENGINE='' B9R_RUNTIME=''
    source "$config"
    test -z "$B9R_ENGINE"
    test -z "$B9R_RUNTIME"
)

cp "$config" "$scratch/generated-config"
: >"$MOCK_CALLS"
B9R_RUNTIME=gvisor b9r setup --check
grep -Eq '^create --name b9r-setup-.* --runtime runsc ' "$MOCK_CALLS"
cmp "$config" "$scratch/generated-config"

printf '# Manual configuration\nexport B9R_ENGINE=docker\nexport B9R_RUNTIME=sysbox\n' >"$config"
cp "$config" "$scratch/custom-config"
: >"$MOCK_CALLS"
for pair in 'podman sysbox' 'podman gvisor' 'docker invalid'; do
    read -r engine runtime <<<"$pair"
    if B9R_ENGINE=$engine B9R_RUNTIME=$runtime b9r setup --check >failure 2>&1; then
        printf 'An unsupported backend passed validation.\n' >&2
        exit 1
    fi
    grep -q 'unsupported engine/runtime' failure
done
if B9R_ENGINE='' b9r setup --check >failure 2>&1 || B9R_RUNTIME='' b9r setup --check >failure 2>&1; then
    printf 'An explicitly empty environment variable was replaced by a file default.\n' >&2
    exit 1
fi
test ! -s "$MOCK_CALLS"
if MOCK_FAIL_START=1 b9r setup --check >failure 2>&1; then exit 1; fi
cmp "$config" "$scratch/custom-config"
b9r setup --check
cmp "$config" "$scratch/custom-config"

# Keep the menu tests independent of the runner's installed APT packages.
printf '#!/usr/bin/env bash\nexit 1\n' >"$scratch/bin/dpkg-query"
printf '#!/usr/bin/env bash\nprintf "runsc fixture\\n"\n' >"$scratch/bin/runsc"
chmod +x "$scratch/bin/dpkg-query" "$scratch/bin/runsc"

: >"$MOCK_CALLS"
printf 'skip\ngvisor\n' | script -qefc 'b9r setup' /dev/null >menu
grep -Fq 'Keeping the configured workspace runtime sysbox' menu
grep -Eq '^create --name b9r-setup-.* --runtime sysbox-runc ' "$MOCK_CALLS"
cmp "$config" "$scratch/custom-config"

rm -- "$config"
: >"$MOCK_CALLS"
printf 'invalid\nskip\ngvisor\n' | script -qefc 'b9r setup' /dev/null >menu
grep -Fq 'Choose docker, podman, or skip.' menu
grep -Fq 'Runtime to install or update [sysbox/gvisor/skip] (default sysbox)' menu
grep -Eq '^create --name b9r-setup-.* --runtime runsc ' "$MOCK_CALLS"
grep -Fxq 'export B9R_RUNTIME="${B9R_RUNTIME-gvisor}"' "$config"
