#!/usr/bin/env bash
set -euo pipefail

# Called only by the interactive module-dispatch path. Stdout here is the
# dispatcher's stderr; diagnostics from the helper and worker are discarded.
root=$1
source "$root/lib/defaults.sh"
origin=$B9R_DEFAULT_BAIBYSITTER_GIT_URL
[[ -n ${HOME-} && $root -ef $HOME/.baibysitter && -d $root/.git ]] || exit 0

# The CLI may have been invoked from another repository or a Git hook.
vars=$(git rev-parse --local-env-vars)
while IFS= read -r var; do unset "$var"; done <<<"$vars"
export GIT_NO_LAZY_FETCH=1

installed() { git -C "$root" "$@"; }
[[ $(installed config --local --get remote.origin.url) == "$origin" &&
    $(installed rev-parse --is-shallow-repository) == false &&
    $(installed config --bool --get remote.origin.promisor) != true ]] || exit 0
branch=$(installed symbolic-ref --quiet HEAD)
[[ $branch == refs/heads/* ]] || exit 0
head=$(installed rev-parse --verify HEAD)
channel=$(installed ls-remote --get-url origin) # Config lookup only; no connection.

# Keep the cooldown per installed checkout and channel, not per HEAD. In
# particular, updating or committing locally must not schedule an early retry.
cache_base=${XDG_CACHE_HOME:-$HOME/.cache}
[[ $cache_base == /* ]] || cache_base="$HOME/.cache"
key=$(printf '%s\0' "$root" "$channel" "$branch" | sha256sum)
cache=$(realpath -m -- "$cache_base/baibysitter/update-notice/${key%% *}")
case "$cache" in "$root"|"$root"/*) exit 0 ;; esac
umask 077
mkdir -p -- "$cache"
[[ -O $cache && $(stat -c %a -- "$cache") == 700 ]] || exit 0
exec {lock_fd}>>"$cache/lock"
flock -n "$lock_fd" || exit 0

if [[ -f $cache/notice ]]; then
    {
        if IFS= read -r checked && [[ $checked == "$head" &&
            $(installed symbolic-ref --quiet HEAD) == "$branch" &&
            $(installed rev-parse --verify HEAD) == "$head" ]]; then
            printf '%s\n' 'b9r: Update available. Run b9r update to fast-forward:'
            cat
        fi
    } <"$cache/notice"
    rm -f -- "$cache/notice"
fi
now=$(date +%s)
if [[ -f $cache/attempt ]]; then
    last=$(stat -c %Y -- "$cache/attempt")
    (( now - last >= 86400 )) || exit 0
fi

check_upstream() (
    local tmp format upstream
    # Fetch into a throwaway repository. The alternate makes installed objects
    # readable for negotiation and ancestry without touching the installed Git
    # directory, its locks, refs, or FETCH_HEAD.
    format=$(installed rev-parse --show-object-format)
    [[ $root != *$'\n'* ]] || return 0
    tmp=$(mktemp -d -- "$cache/check.XXXXXXXX")
    trap 'rm -rf -- "$tmp"' EXIT
    git init --quiet --bare --template= --object-format="$format" "$tmp/repo"
    printf '%s\n' "$root/.git/objects" >"$tmp/repo/objects/info/alternates"

    scratch_git() { git --git-dir="$tmp/repo" -c core.hooksPath=/dev/null "$@"; }
    # Don't silently check a different URL if a rewrite was checkout-local.
    [[ $(scratch_git ls-remote --get-url "$origin") == "$channel" ]] || return 0
    export GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=/bin/false SSH_ASKPASS=/bin/false
    export GIT_ALLOW_PROTOCOL=${GIT_ALLOW_PROTOCOL-https}
    timeout -k 2s 20s git --git-dir="$tmp/repo" -c core.hooksPath=/dev/null -c credential.helper= \
        fetch --no-tags --no-auto-maintenance --no-recurse-submodules --negotiation-tip="$head" \
        -- "$origin" "$branch:refs/b9r/checked"
    upstream=$(scratch_git rev-parse --verify refs/b9r/checked)
    [[ $head != "$upstream" ]] || return 0
    scratch_git merge-base --is-ancestor "$head" "$upstream" || return 0

    {
        printf '%s\n' "$head"
        # Keep terminal control bytes and long subjects out of the notice.
        scratch_git log --no-color --no-notes --no-show-signature --format='  - %s' \
            -n 6 "$head..$upstream" -- |
            LC_ALL=C tr -cd '\n\40-\176' | cut -c 1-120 |
            awk 'NR <= 5 { print } NR == 6 { print "  - ..." }'
    } >"$tmp/notice"
    mv -fT -- "$tmp/notice" "$cache/notice"
)

# Record the attempt even if the network is down. The detached worker inherits
# the per-channel lock; the calling command does not wait for it.
touch -- "$cache/attempt"
trap '' HUP
check_upstream </dev/null >/dev/null 2>&1 &
