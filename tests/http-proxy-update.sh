#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "${BASH_SOURCE[0]%/*}/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
mkdir -p "$scratch/bin"
export CALLS="$scratch/calls" PATH="$scratch/bin:$PATH"
cat >"$scratch/bin/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$CALLS"
[[ $# == 6 && $1 == image && $2 == build && $3 == --pull && $4 == --tag &&
   $5 == b9r-proxy-http:1 && $6 == */proxies/squid ]]
STUB
chmod +x "$scratch/bin/docker"
# Docker update refreshes the selected tag without restarting or removing a live container.
mkdir -p "$scratch/checkout/hooks/update" "$scratch/checkout/lib/engines" "$scratch/checkout/proxies/squid"
cp "$root/hooks/update/15-http-proxy" "$scratch/checkout/hooks/update/"
cp "$root/lib/config.sh" "$root/lib/defaults.sh" "$scratch/checkout/lib/"
cp "$root/lib/engines/"*.sh "$scratch/checkout/lib/engines/"
cp "$root/proxies/squid/proxy.sh" "$scratch/checkout/proxies/squid/"
printf 'export B9R_ENGINE=docker\n' >"$scratch/checkout/config.sh"
"$scratch/checkout/hooks/update/15-http-proxy"
diff -u <(printf 'image build --pull --tag b9r-proxy-http:1 %s/proxies/squid\n' "$scratch/checkout") "$CALLS"
# Podman is deliberately a no-op until managed proxy support is ported.
printf 'export B9R_ENGINE=podman\n' >"$scratch/checkout/config.sh"
: >"$CALLS"
"$scratch/checkout/hooks/update/15-http-proxy"
test ! -s "$CALLS"
printf 'PASS: HTTP proxy update pulls/builds only on Docker and never touches a live container.\n'
