#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
mkdir -p "$scratch/bin" "$scratch/project dir"
file="$scratch/project dir/compose.yaml"
touch "$file"
export PATH="$scratch/bin:$PATH" MOCK_CALLS="$scratch/calls"
export MOCK_COMPOSE_VERSION=v2.33.1 MOCK_COMPOSE_FILE="$file"
export COMPOSE_PROJECT_NAME=foreign COMPOSE_FILE=foreign.yaml COMPOSE_PROFILES=other COMPOSE_REMOVE_ORPHANS=true
export DOCKER_HOST=tcp://foreign:2375 DOCKER_CONTEXT=foreign
socket=unix:///run/docker.sock

cat >"$scratch/bin/docker" <<'STUB'
#!/usr/bin/env bash
set -eu
[[ -z ${!COMPOSE_@} ]]
if [[ $1 == --host ]]; then
    [[ $2 == unix:///run/docker.sock && ! ${DOCKER_HOST+x} && ! ${DOCKER_CONTEXT+x} ]]
    shift 2
fi
printf '%q ' "$@" >>"$MOCK_CALLS"
printf '\n' >>"$MOCK_CALLS"
[[ $1 == compose ]]
shift
if [[ $* == 'version --short' ]]; then
    [[ $MOCK_COMPOSE_VERSION != missing ]] || exit 1
    printf '%s\n' "$MOCK_COMPOSE_VERSION"
    exit
fi
[[ $1 == --project-name && $2 == b9r-test && $3 == --project-directory && $4 == "${MOCK_COMPOSE_FILE%/*}" ]]
[[ $5 == --file && $6 == "$MOCK_COMPOSE_FILE" && $7 == --env-file && $8 == /dev/null ]]
shift 8
case "$1" in
    config) [[ $# == 2 && $2 == --quiet ]] ;;
    up) [[ $* == 'up --detach --no-deps --wait --wait-timeout 12 service' ]]
        exit "${MOCK_UP_STATUS:-0}" ;;
    *) exit 99 ;;
esac
STUB
chmod +x "$scratch/bin/docker"
source "$root/lib/engines/docker.sh"

for good in v2.33.1 2.34.0 2.40.3+ds1 v5.0.0; do
    engine_compose_version_supported "$good"
done
for bad in v2.32.9 2.33.0 1.99.99 v2.33.1-rc.1 unknown ''; do
    if engine_compose_version_supported "$bad"; then exit 1; fi
done
engine_compose_config "$socket" "$file" b9r-test
engine_compose_up "$socket" "$file" b9r-test service 12
[[ $COMPOSE_PROJECT_NAME == foreign && $DOCKER_CONTEXT == foreign ]]
status=0
MOCK_UP_STATUS=47 engine_compose_up "$socket" "$file" b9r-test service 12 || status=$?
[[ $status == 47 ]]
before=$(wc -l <"$MOCK_CALLS")
for version in missing v2.26.1 v2.33.1-rc.1 unknown; do
    if MOCK_COMPOSE_VERSION=$version engine_compose_up "$socket" "$file" b9r-test service 12 2>"$scratch/error"; then exit 1; fi
    grep -Fq 'Docker Compose 2.33.1 or newer is required' "$scratch/error"
done
[[ $(wc -l <"$MOCK_CALLS") == $((before + 4)) ]]
before=$(wc -l <"$MOCK_CALLS")
if engine_compose_config "$socket" "$file" -bad 2>/dev/null; then exit 1; fi
if engine_compose_up "$socket" "$file" b9r-test --bad 12 2>/dev/null; then exit 1; fi
if engine_compose_up "$socket" "$file" b9r-test service 0 2>/dev/null; then exit 1; fi
[[ $(wc -l <"$MOCK_CALLS") == "$before" ]]

# Exercise explicit maintenance with no host package operations.
B9R_ROOT="$root"
source "$root/lib/host-setup.sh"
setup_compose_package() { printf '%s\n' docker-compose; }
setup_package_version() { return 1; }
setup_require_apt() { :; }
setup_as_root() { [[ $* == 'apt-get update' ]]; }
setup_candidate() { printf '%s\n' "$MOCK_CANDIDATE"; }
setup_confirm() { [[ ${MOCK_APPROVE:-no} == yes ]]; }
setup_apt_install() {
    [[ $* == 'docker-compose=2.40.3-1' ]]
    printf '%s\n' "$*" >"$scratch/install"
    MOCK_COMPOSE_VERSION=2.40.3+ds1
}
MOCK_COMPOSE_VERSION=v2.33.1 setup_maintain compose >"$scratch/status"
grep -Fq 'already compatible' "$scratch/status"
[[ ! -e $scratch/install ]]
export MOCK_COMPOSE_VERSION=missing MOCK_CANDIDATE=2.26.1-4
if setup_maintain compose 2>"$scratch/error"; then exit 1; fi
grep -Fq 'no compatible docker-compose APT candidate' "$scratch/error"
[[ ! -e $scratch/install ]]
MOCK_CANDIDATE=2.40.3-1
if setup_maintain compose; then exit 1; fi
[[ ! -e $scratch/install ]]
MOCK_APPROVE=yes setup_maintain compose
[[ $(<"$scratch/install") == docker-compose=2.40.3-1 ]]
printf 'Compose adapter and opt-in maintenance checks passed.\n'
