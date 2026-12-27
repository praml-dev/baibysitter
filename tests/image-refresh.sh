#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
mkdir "$scratch/bin"
export REFRESH_CALLS="$scratch/calls"
script="$root/images/default-rootfs/usr/local/bin/b9r-refresh-image"

# Mock every external command, including rm: never change the real host.
cat >"$scratch/bin/stub" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
cmd=${0##*/}
printf '%s %s\n' "$cmd" "$*" >>"$REFRESH_CALLS"
case "$cmd" in
    id) [[ $* == '-u' ]]; printf '%s\n' "${FIXTURE_UID-0}" ;;
    apt-get)
        [[ $DEBIAN_FRONTEND == noninteractive ]]
        [[ ${FAIL_STEP-} != apt || $* != *update ]] ;;
    pi)
        if [[ $* == 'update --all' ]]; then
            [[ $PI_CODING_AGENT_DIR == /etc/skel/.pi/agent ]]
            [[ $npm_config_ignore_scripts == true && $npm_config_engine_strict == true ]]
            [[ ${FAIL_STEP-} != pi ]]
        else
            [[ $* == --version ]]
        fi ;;
    npm)
        [[ $npm_config_ignore_scripts == true && $npm_config_engine_strict == true &&
           $npm_config_audit == false && $npm_config_fund == false && $npm_config_prefer_online == true ]]
        case "$*" in
            'root -g') printf '/fixture/node_modules\n' ;;
            'view @openai/codex@latest version') printf '0.180.0\n' ;;
            'install -g @openai/codex@latest'|'cache clean --force') : ;;
            *) exit 99 ;;
        esac ;;
    node)
        [[ $1 == -p && $3 == /fixture/node_modules/@openai/codex/package.json ]]
        printf '%s\n' "${FIXTURE_CODEX_VERSION-0.179.0}" ;;
    rm) [[ $1 == -rf && $2 == /var/lib/apt/lists/* ]] ;;
    codex|claude) [[ $* == --version ]] ;;
    *) exit 99 ;;
esac
STUB
chmod +x "$scratch/bin/stub"
for name in id apt-get pi npm node rm codex claude; do ln -s stub "$scratch/bin/$name"; done

run_refresh() {
    local expected=$1 status=0
    : >"$REFRESH_CALLS"
    PATH="$scratch/bin:$PATH" /bin/sh "$script" >"$scratch/out" 2>"$scratch/err" || status=$?
    [[ $status == "$expected" ]]
}

run_refresh 0
grep -Fxq 'apt-get -o APT::Update::Error-Mode=any update' "$REFRESH_CALLS"
grep -Fxq 'apt-get upgrade --with-new-pkgs -y' "$REFRESH_CALLS"
grep -Fxq 'apt-get clean' "$REFRESH_CALLS"
grep -Fxq 'pi update --all' "$REFRESH_CALLS"
grep -Fxq 'npm install -g @openai/codex@latest' "$REFRESH_CALLS"
grep -Fxq 'npm cache clean --force' "$REFRESH_CALLS"

FIXTURE_CODEX_VERSION=0.180.0 run_refresh 0
! grep -Fq 'npm install -g' "$REFRESH_CALLS"
FAIL_STEP=apt run_refresh 1
! grep -Eq '^apt-get upgrade|^pi |^npm ' "$REFRESH_CALLS"
FAIL_STEP=pi run_refresh 1
! grep -Eq '^npm |^node ' "$REFRESH_CALLS"
FIXTURE_UID=1000 run_refresh 1
test "$(cat "$REFRESH_CALLS")" = 'id -u'
grep -Fq 'requires root' "$scratch/err"
echo 'Image refresh package-manager checks passed.'
