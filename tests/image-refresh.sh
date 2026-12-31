#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
export FIXTURE_ROOT="$scratch/root" FIXTURE_OVERLAY="$scratch/overlay" REFRESH_CALLS="$scratch/calls"
rootfs="$root/images/default-rootfs"
mkdir -p "$scratch/bin" "$FIXTURE_ROOT/etc/b9r/image.d" "$FIXTURE_ROOT/etc/sudoers.d" "$FIXTURE_ROOT/etc/skel/.config/b9r" \
    "$FIXTURE_ROOT/etc/skel/.pi/agent" "$FIXTURE_ROOT/usr/local/bin" "$FIXTURE_ROOT/run"

# Redirect only fixed image paths into this disposable test root. Real
# package-manager commands and host APT cleanup are replaced by stubs.
sed -e "s|/etc/b9r/image.d|$FIXTURE_ROOT/etc/b9r/image.d|g" \
    -e "s|^overlay=/tmp/b9r-rootfs$|overlay=$FIXTURE_OVERLAY|" \
    -e "/^    cp /s| /$| \"$FIXTURE_ROOT/\"|" \
    "$rootfs/usr/local/bin/b9r-image" >"$scratch/image"
# Preserve actual relative symlinks and rewrite only their real targets.
image_hooks="$FIXTURE_ROOT/etc/b9r/image.d"
cp -a "$rootfs/etc/b9r/image.d/." "$image_hooks/"
for hook in "$image_hooks"/{bootstrap,scripts}/*; do
    test -x "$hook"
    [[ ! -L $hook ]] || continue
    sed -i -e "s|/etc/skel|$FIXTURE_ROOT/etc/skel|g" \
        -e "s|/usr/local/bin|$FIXTURE_ROOT/usr/local/bin|g" \
        -e "s|/opt/nvm|$FIXTURE_ROOT/opt/nvm|g" \
        -e "s|/run/docker.sock|$FIXTURE_ROOT/run/docker.sock|g" \
        -e "s|/run/b9r-workspace-helper/docker.sock|$FIXTURE_ROOT/run/b9r-workspace-helper/docker.sock|g" \
        -e "s|/etc/sudoers.d|$FIXTURE_ROOT/etc/sudoers.d|g" "$hook"
done
for phase in bootstrap update; do
    for name in 10-apt 25-node 30-pi 40-codex 50-claude 90-cleanup; do
        test "$(readlink "$image_hooks/$phase/$name")" = "../scripts/$name"
        test -x "$image_hooks/$phase/$name"
    done
done
printf 'fixture-bashrc\n' >"$FIXTURE_ROOT/etc/skel/.config/b9r/bashrc"
: >"$FIXTURE_ROOT/etc/skel/.pi/agent/auth.json"
: >"$FIXTURE_ROOT/usr/local/bin/b9r-workspace-helper"
printf '#!/bin/sh\nexit 99\n' >"$image_hooks/bootstrap/15-ignored"
printf '#!/bin/sh\nprintf "extra %%s\\n" "$1" >>"$REFRESH_CALLS"\n' >"$image_hooks/bootstrap/35-extra"
chmod +x "$image_hooks/bootstrap/35-extra"
printf '#!/bin/sh\nprintf "update-only %%s\\n" "$1" >>"$REFRESH_CALLS"\n' >"$image_hooks/update/35-extra"
chmod +x "$image_hooks/update/35-extra"

# Exercise the Node hook's install/refresh decisions without network or host
# package changes. Model only the NVM commands deliberately used by the hook.
export NVM_FIXTURE="$scratch/nvm.sh"
export FIXTURE_NVM_VERSION=$(sed -n "s/^NVM_VERSION='\(.*\)'$/\1/p" "$rootfs/etc/b9r/image.d/scripts/25-node")
cat >"$NVM_FIXTURE" <<'NVM'
nvm() {
    printf 'nvm %s\n' "$*" >>"$REFRESH_CALLS"
    case "$1" in
        --version) printf '%s\n' "${NVM_VERSION#v}" ;;
        version-remote)
            [[ $2 == 24 ]]
            printf '%s\n' "${FIXTURE_NODE_VERSION-v24.1.0}" ;;
        install)
            [[ $2 == -b && $3 =~ ^v24\.[0-9]+\.[0-9]+$ ]]
            if [[ $# == 4 ]]; then
                [[ $4 == --reinstall-packages-from=v* ]]
                test -d "$NVM_DIR/versions/node/${4#*=}"
            fi
            mkdir -p "$NVM_DIR/versions/node/$3/bin"
            printf '#!/bin/sh\nprintf "%%s\\n" "%s"\n' "$3" >"$NVM_DIR/versions/node/$3/bin/node"
            chmod +x "$NVM_DIR/versions/node/$3/bin/node" ;;
        alias) [[ $2 == default && -n $3 ]] ;;
        uninstall) /bin/rm -rf -- "$NVM_DIR/versions/node/$2" ;;
        cache) [[ $2 == clear ]] ;;
        *) return 99 ;;
    esac
}
NVM

cat >"$scratch/bin/stub" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
cmd=${0##*/}
printf '%s %s\n' "$cmd" "$*" >>"$REFRESH_CALLS"
case "$cmd" in
    id) [[ $* == '-u' ]]; printf '%s\n' "${FIXTURE_UID-0}" ;;
    curl)
        url=${@: -1}
        [[ $url == https://raw.githubusercontent.com/nvm-sh/nvm/v*/install.sh ]]
        cat <<'INSTALLER'
set -eu
test "$PROFILE" = /dev/null
test "$METHOD" = script
test "$NVM_INSTALL_VERSION" = "$FIXTURE_NVM_VERSION"
/bin/cp "$NVM_FIXTURE" "$NVM_DIR/nvm.sh"
INSTALLER
        ;;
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
        [[ -z ${NPM_CONFIG_PREFIX+x}${npm_config_prefix+x}${PREFIX+x} ]]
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
    chmod) [[ $* == "0440 $FIXTURE_ROOT/etc/sudoers.d/90-b9r" ]] ;;
    visudo) [[ $* == "-c -f $FIXTURE_ROOT/etc/sudoers.d/90-b9r" ]] ;;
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
for name in id apt-get cp pi npm node rm codex claude curl visudo; do ln -s stub "$scratch/bin/$name"; done

run_image() {
    local expected=$1 status=0
    shift
    : >"$REFRESH_CALLS"
    PATH="$scratch/bin:$PATH" /bin/sh "${FIXTURE_IMAGE:-$scratch/image}" "$@" >"$scratch/out" 2>"$scratch/err" || status=$?
    [[ $status == "$expected" ]]
}
check_order() {
    local mode=$1
    local hooks=(10-apt)
    if [[ $mode == bootstrap ]]; then hooks+=(12-git 15-sudo 20-skeleton); fi
    hooks+=(25-node 30-pi 35-extra 40-codex 50-claude 90-cleanup)
    diff -u <(for hook in "${hooks[@]}"; do printf 'b9r-image %s: %s\n' "$mode" "$hook"; done) \
        <(grep "^b9r-image $mode:" "$scratch/out")
}
# Make the staged files private like a checkout created by the installer.
(
    umask 077
    mkdir -p "$FIXTURE_OVERLAY/etc/sudoers.d" "$FIXTURE_OVERLAY/usr/local/bin"
    : >"$FIXTURE_OVERLAY/etc/overlay-data"
    cp "$rootfs/etc/sudoers.d/90-b9r" "$FIXTURE_OVERLAY/etc/sudoers.d/90-b9r"
    install -m 700 "$scratch/image" "$FIXTURE_OVERLAY/usr/local/bin/b9r-image"
    mkdir -p "$FIXTURE_OVERLAY/etc/b9r"
    mv "$image_hooks" "$FIXTURE_OVERLAY/etc/b9r/image.d"
)
chmod 751 "$FIXTURE_ROOT/etc"
FIXTURE_IMAGE="$FIXTURE_OVERLAY/usr/local/bin/b9r-image" run_image 0 bootstrap
check_order bootstrap
test -L "$image_hooks/bootstrap/25-node"
grep -Fxq 'extra bootstrap' "$REFRESH_CALLS"
! grep -q '^update-only ' "$REFRESH_CALLS"
test "$(stat -c %a "$FIXTURE_ROOT/usr/local/bin/b9r-image")" = 755
test "$(grep -Fc 'apt-get -o APT::Update::Error-Mode=any update' "$REFRESH_CALLS")" = 1
! grep -Fq 'apt-get upgrade' "$REFRESH_CALLS"
grep -Fxq 'apt-get install -y --no-install-recommends git openssh-client' "$REFRESH_CALLS"
grep -Fxq 'apt-get install -y --no-install-recommends xz-utils' "$REFRESH_CALLS"
grep -Fxq 'apt-get install -y --no-install-recommends claude-code' "$REFRESH_CALLS"
grep -Fxq 'npm install -g @earendil-works/pi-coding-agent' "$REFRESH_CALLS"
grep -Fxq 'npm install -g @openai/codex' "$REFRESH_CALLS"
grep -Fxq 'pi update --extensions' "$REFRESH_CALLS"
test "$(cat "$FIXTURE_ROOT/etc/skel/.bashrc")" = fixture-bashrc
test "$(stat -c %a "$FIXTURE_ROOT/etc/skel/.pi/agent/auth.json")" = 600
test "$(stat -c %a "$FIXTURE_ROOT/usr/local/bin/b9r-workspace-helper")" = 755
test "$(readlink "$FIXTURE_ROOT/opt/nvm/current")" = versions/node/v24.1.0
! test -e "$FIXTURE_ROOT/usr/local/bin/npm"
grep -Fxq 'nvm install -b v24.1.0' "$REFRESH_CALLS"
test "$(readlink "$FIXTURE_ROOT/run/docker.sock")" = "$FIXTURE_ROOT/run/b9r-workspace-helper/docker.sock"
run_image 0 bootstrap
test "$(grep -c '^fixture-bashrc$' "$FIXTURE_ROOT/etc/skel/.bashrc")" = 1
! grep -Eq '^curl |^nvm install' "$REFRESH_CALLS"

run_image 0 update
check_order update
grep -Fxq 'update-only update' "$REFRESH_CALLS"
! grep -q '^extra ' "$REFRESH_CALLS"
test "$(grep -Fc 'apt-get -o APT::Update::Error-Mode=any update' "$REFRESH_CALLS")" = 1
grep -Fxq 'apt-get upgrade --with-new-pkgs -y' "$REFRESH_CALLS"
! grep -Fq 'apt-get install -y' "$REFRESH_CALLS"
grep -Fxq 'apt-get clean' "$REFRESH_CALLS"
grep -Fxq 'pi update --all' "$REFRESH_CALLS"
grep -Fxq 'npm install -g @openai/codex@latest' "$REFRESH_CALLS"
grep -Fxq 'npm cache clean --force' "$REFRESH_CALLS"

# A new Node patch migrates existing global agent packages before switching
# the stable path; an unchanged release does not install anything again.
! grep -Eq '^nvm install|^curl ' "$REFRESH_CALLS"
FIXTURE_NODE_VERSION=v24.2.0 run_image 0 update
grep -Fxq 'nvm install -b v24.2.0 --reinstall-packages-from=v24.1.0' "$REFRESH_CALLS"
test "$(readlink "$FIXTURE_ROOT/opt/nvm/current")" = versions/node/v24.2.0
test ! -d "$FIXTURE_ROOT/opt/nvm/versions/node/v24.1.0"
FIXTURE_NODE_VERSION=v25.0.0 run_image 1 update
test "$(readlink "$FIXTURE_ROOT/opt/nvm/current")" = versions/node/v24.2.0
! grep -Eq '^nvm install|^pi |^npm ' "$REFRESH_CALLS"
export FIXTURE_NODE_VERSION=v24.2.0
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
