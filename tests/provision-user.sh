#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
mkdir "$scratch/bin"
export CALLS="$scratch/calls" PATH="$scratch/bin:$PATH"

for command in groupadd useradd usermod; do
    cat >"$scratch/bin/$command" <<'STUB'
#!/usr/bin/env bash
printf '%s %s\n' "${0##*/}" "$*" >>"$CALLS"
STUB
    chmod +x "$scratch/bin/$command"
done

"$root/images/default-rootfs/usr/local/bin/b9r-provision-user" alice 1200 1300
cat >"$scratch/expected" <<'EXPECTED'
groupadd --gid 1300 -- alice
useradd --uid 1200 --gid 1300 --home-dir /home/alice --create-home --shell /bin/bash --no-log-init -- alice
usermod --append --groups sudo -- alice
EXPECTED
diff -u "$scratch/expected" "$CALLS"
for recipe in "$root"/images/debian-13/Dockerfile "$root"/images/ubuntu-24.04/Dockerfile; do
    grep -Eq '(^|[[:space:]])sudo([[:space:]\\]|$)' "$recipe"
done
grep -Fxq '%sudo ALL=(ALL:ALL) NOPASSWD: ALL' "$root/images/default-rootfs/etc/sudoers.d/90-b9r"
grep -Fxq 'visudo -c -f /etc/sudoers.d/90-b9r' "$root/images/default-rootfs/etc/b9r/image.d/bootstrap/15-sudo"
printf 'Workspace sudo provisioning checks passed.\n'
