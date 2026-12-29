#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "${BASH_SOURCE[0]%/*}/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
mkdir -p "$scratch/bin"
export CALLS="$scratch/calls" PATH="$scratch/bin:$PATH"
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
cp "$root/lib/config.sh" "$root/lib/defaults.sh" "$scratch/checkout/lib/"
cp "$root/lib/engines/"*.sh "$scratch/checkout/lib/engines/"
cp "$root/proxies/squid/"* "$scratch/checkout/proxies/squid/"
printf 'export B9R_ENGINE=docker\n' >"$scratch/checkout/config.sh"
"$scratch/checkout/hooks/update/15-http-proxy"
grep -Fq 'build --pull squid' "$CALLS"
grep -Fq "$scratch/checkout/proxies/squid/compose.yaml" "$CALLS"
! grep -Eq ' up |container (start|create|rm)' "$CALLS"
# Podman is deliberately a no-op until managed proxy support is ported.
printf 'export B9R_ENGINE=podman\n' >"$scratch/checkout/config.sh"
: >"$CALLS"
"$scratch/checkout/hooks/update/15-http-proxy"
test ! -s "$CALLS"
printf 'PASS: HTTP proxy update builds through Compose only on Docker and never starts the service.\n'
