#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "${BASH_SOURCE[0]%/*}/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
mkdir -p "$scratch/bin"
export HOME="$scratch/home" CALLS="$scratch/calls" PATH="$scratch/bin:$PATH"
cat >"$scratch/bin/docker" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$CALLS"
case "$*" in
  'compose version --short') printf '2.40.3\n' ;;
  *' config --quiet') : ;;
  *' build --pull squid') : ;;
  *) printf 'unexpected Docker invocation: %s\n' "$*" >&2; exit 97 ;;
esac
STUB
chmod +x "$scratch/bin/docker"
# Compose builds the managed image with --pull without starting or replacing Squid.
mkdir -p "$scratch/checkout/hooks/update" "$scratch/checkout/lib/engines" "$scratch/checkout/proxies/squid"
cp "$root/hooks/update/15-http-proxy" "$scratch/checkout/hooks/update/"
cp "$root/lib/defaults.sh" "$scratch/checkout/lib/"
cp "$root/lib/engines/"*.sh "$scratch/checkout/lib/engines/"
cp -a "$root/proxies/squid/." "$scratch/checkout/proxies/squid/"
B9R_ROOT="$scratch/checkout" B9R_ENGINE=docker B9R_RUNTIME=runc "$scratch/checkout/hooks/update/15-http-proxy"
grep -Fq 'build --pull squid' "$CALLS"
grep -Fq "$scratch/checkout/proxies/squid/compose.yaml" "$CALLS"
! grep -Eq ' up |container (start|create|rm)' "$CALLS"
# The hook always delegates; it does not skip the update when Docker is absent.
mkdir "$scratch/no-engine"
ln -s "$(command -v bash)" "$scratch/no-engine/bash"
cat >"$scratch/checkout/proxies/squid/proxy.sh" <<'STUB'
#!/usr/bin/env bash
[[ $1 == update ]]
exit 19
STUB
status=0
PATH="$scratch/no-engine" B9R_ROOT="$scratch/checkout" B9R_ENGINE=docker B9R_RUNTIME=runc "$scratch/checkout/hooks/update/15-http-proxy" || status=$?
test "$status" = 19
printf 'PASS: HTTP proxy update builds through Compose without starting the service.\n'
