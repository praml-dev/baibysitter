#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
export FIXTURE_ROOT="$scratch/root" FIXTURE_OVERLAY="$scratch/overlay" REFRESH_CALLS="$scratch/calls"
rootfs="$root/images/default-rootfs"
mkdir -p "$scratch/bin" "$FIXTURE_ROOT/etc/b9r/image.d" "$FIXTURE_ROOT/etc/skel/.config/b9r" \
    "$FIXTURE_ROOT/etc/skel/.pi/agent" "$FIXTURE_ROOT/usr/local/bin" "$FIXTURE_ROOT/run"

# Redirect only fixed image paths into this disposable test root. Real
# package-manager commands and host APT cleanup are replaced by stubs.
sed -e "s|/etc/b9r/image.d|$FIXTURE_ROOT/etc/b9r/image.d|g" \
    -e "s|^overlay=/tmp/b9r-rootfs$|overlay=$FIXTURE_OVERLAY|" \
    -e "/^    cp /s| /$| \"$FIXTURE_ROOT/\"|" \
    "$rootfs/usr/local/bin/b9r-image" >"$scratch/image"
for hook in "$rootfs"/etc/b9r/image.d/*; do
    test -x "$hook"
    name=${hook##*/}
    sed -e "s|/etc/skel|$FIXTURE_ROOT/etc/skel|g" \
        -e "s|/usr/local/bin|$FIXTURE_ROOT/usr/local/bin|g" \
        -e "s|/run/docker.sock|$FIXTURE_ROOT/run/docker.sock|g" \
        -e "s|/run/b9r-dind/docker.sock|$FIXTURE_ROOT/run/b9r-dind/docker.sock|g" \
        "$hook" >"$FIXTURE_ROOT/etc/b9r/image.d/$name"
    chmod +x "$FIXTURE_ROOT/etc/b9r/image.d/$name"
done
printf 'fixture-bashrc\n' >"$FIXTURE_ROOT/etc/skel/.config/b9r/bashrc"
: >"$FIXTURE_ROOT/etc/skel/.pi/agent/auth.json"
: >"$FIXTURE_ROOT/usr/local/bin/b9r-dind"
printf '#!/bin/sh\nexit 99\n' >"$FIXTURE_ROOT/etc/b9r/image.d/15-ignored"
printf '#!/bin/sh\nprintf "extra %%s\\n" "$1" >>"$REFRESH_CALLS"\n' >"$FIXTURE_ROOT/etc/b9r/image.d/35-extra"
chmod +x "$FIXTURE_ROOT/etc/b9r/image.d/35-extra"

cat >"$scratch/bin/stub" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
cmd=${0##*/}
printf '%s %s\n' "$cmd" "$*" >>"$REFRESH_CALLS"
case "$cmd" in
    id) [[ $* == '-u' ]]; printf '%s\n' "${FIXTURE_UID-0}" ;;
    apt-get)
        [[ $DEBIAN_FRONTEND == noninteractive ]]
        if [[ -n ${FIXTURE_IMAGE-} ]]; then
            [[ ! -e $FIXTURE_OVERLAY && $(stat -c %a "$FIXTURE_ROOT/etc") == 751 &&
               $(stat -c %a "$FIXTURE_ROOT/etc/overlay-data") == 644 ]]
        fi
        [[ ${FAIL_STEP-} != apt || $* != *update ]] ;;
    cp)
        [[ $# == 3 && $1 == -R && $2 == "$FIXTURE_OVERLAY/." && $3 == "$FIXTURE_ROOT/" ]]
        /bin/cp "$@" ;;
    pi)
        [[ $PI_CODING_AGENT_DIR == "$FIXTURE_ROOT/etc/skel/.pi/agent" ]]
        [[ $npm_config_ignore_scripts == true && $npm_config_engine_strict == true ]]
        case "$*" in
            'update --all'|'update --extensions') [[ ${FAIL_STEP-} != pi ]] ;;
            --version) : ;;
            *) exit 99 ;;
        esac ;;
    npm)
        [[ $npm_config_ignore_scripts == true && $npm_config_engine_strict == true &&
           $npm_config_audit == false && $npm_config_fund == false && $npm_config_prefer_online == true ]]
        case "$*" in
            'root -g') printf '/fixture/node_modules\n' ;;
            'view @openai/codex@latest version') printf '0.180.0\n' ;;
            'install -g @earendil-works/pi-coding-agent'|'install -g @openai/codex'|'install -g @openai/codex@latest'|'cache clean --force') : ;;
            *) exit 99 ;;
        esac ;;
    node)
        [[ $1 == -p && $3 == /fixture/node_modules/@openai/codex/package.json ]]
        printf '%s\n' "${FIXTURE_CODEX_VERSION-0.179.0}" ;;
    rm)
        if [[ $# == 3 && $1 == -rf && $2 == -- && $3 == "$FIXTURE_OVERLAY" ]]; then
            /bin/rm "$@"
        elif [[ $1 == -rf ]]; then
            shift
            for path; do [[ $path == /var/lib/apt/lists/* ]]; done
        else
            [[ $# == 1 && $1 == "$FIXTURE_ROOT/etc/skel/.config/b9r/bashrc" ]]
            /bin/rm -- "$1"
        fi ;;
    codex|claude) [[ $* == --version ]] ;;
    *) exit 99 ;;
esac
STUB
chmod +x "$scratch/bin/stub"
for name in id apt-get cp pi npm node rm codex claude; do ln -s stub "$scratch/bin/$name"; done

run_image() {
    local expected=$1 status=0
    shift
    : >"$REFRESH_CALLS"
    PATH="$scratch/bin:$PATH" /bin/sh "${FIXTURE_IMAGE:-$scratch/image}" "$@" >"$scratch/out" 2>"$scratch/err" || status=$?
    [[ $status == "$expected" ]]
}
check_order() {
    local mode=$1
    diff -u <(for hook in 10-apt 20-skeleton 25-npm 30-pi 35-extra 40-codex 50-claude 90-cleanup; do printf 'b9r-image %s: %s\n' "$mode" "$hook"; done) \
        <(grep "^b9r-image $mode:" "$scratch/out")
}
# Make the staged files private like a checkout created by the installer.
(
    umask 077
    mkdir -p "$FIXTURE_OVERLAY/etc" "$FIXTURE_OVERLAY/usr/local/bin"
    : >"$FIXTURE_OVERLAY/etc/overlay-data"
    install -m 700 "$scratch/image" "$FIXTURE_OVERLAY/usr/local/bin/b9r-image"
)
chmod 751 "$FIXTURE_ROOT/etc"
FIXTURE_IMAGE="$FIXTURE_OVERLAY/usr/local/bin/b9r-image" run_image 0 bootstrap
check_order bootstrap
test "$(stat -c %a "$FIXTURE_ROOT/usr/local/bin/b9r-image")" = 755
test "$(grep -Fc 'apt-get -o APT::Update::Error-Mode=any update' "$REFRESH_CALLS")" = 1
! grep -Fq 'apt-get upgrade' "$REFRESH_CALLS"
grep -Fxq 'apt-get install -y --no-install-recommends claude-code' "$REFRESH_CALLS"
grep -Fxq 'npm install -g @earendil-works/pi-coding-agent' "$REFRESH_CALLS"
grep -Fxq 'npm install -g @openai/codex' "$REFRESH_CALLS"
grep -Fxq 'pi update --extensions' "$REFRESH_CALLS"
test "$(cat "$FIXTURE_ROOT/etc/skel/.bashrc")" = fixture-bashrc
test "$(stat -c %a "$FIXTURE_ROOT/etc/skel/.pi/agent/auth.json")" = 600
test "$(stat -c %a "$FIXTURE_ROOT/usr/local/bin/b9r-dind")" = 755
test "$(readlink "$FIXTURE_ROOT/usr/local/bin/npm")" = ../lib/node_modules/npm/bin/npm-cli.js
test "$(readlink "$FIXTURE_ROOT/run/docker.sock")" = "$FIXTURE_ROOT/run/b9r-dind/docker.sock"
run_image 0 bootstrap
test "$(grep -c '^fixture-bashrc$' "$FIXTURE_ROOT/etc/skel/.bashrc")" = 1

run_image 0 update
check_order update
test "$(grep -Fc 'apt-get -o APT::Update::Error-Mode=any update' "$REFRESH_CALLS")" = 1
grep -Fxq 'apt-get upgrade --with-new-pkgs -y' "$REFRESH_CALLS"
! grep -Fq 'apt-get install -y' "$REFRESH_CALLS"
grep -Fxq 'apt-get clean' "$REFRESH_CALLS"
grep -Fxq 'pi update --all' "$REFRESH_CALLS"
grep -Fxq 'npm install -g @openai/codex@latest' "$REFRESH_CALLS"
grep -Fxq 'npm cache clean --force' "$REFRESH_CALLS"

FIXTURE_CODEX_VERSION=0.180.0 run_image 0 update
! grep -Fq 'npm install -g' "$REFRESH_CALLS"
FAIL_STEP=apt run_image 1 update
! grep -Eq '^apt-get upgrade|^pi |^npm ' "$REFRESH_CALLS"
FAIL_STEP=pi run_image 1 update
! grep -Eq '^npm |^node ' "$REFRESH_CALLS"
FIXTURE_UID=1000 run_image 1 update
test "$(cat "$REFRESH_CALLS")" = 'id -u'
grep -Fq 'requires root' "$scratch/err"
run_image 2 invalid
test ! -s "$REFRESH_CALLS"
run_image 2
test ! -s "$REFRESH_CALLS"
echo 'Image hook dispatch, bootstrap and refresh checks passed.'
