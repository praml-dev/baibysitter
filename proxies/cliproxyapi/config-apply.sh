# Sent as static code to the running, pinned CLIProxyAPI container. All
# transaction data (including probe credentials) arrives over stdin.
set +ax
set -euo pipefail

management_lock_config() {
    local mode=$1
    [[ -f $config && ! -L $config ]] || return 1
    exec 9<"$config" || return
    # CLIProxyAPI v8.1.33 locks this inode for config reads and writes.
    flock "$mode" -w 4 9 && [[ $config -ef /proc/self/fd/9 && ! -L $config ]] &&
        [[ $(stat -Lc '%u:%a:%h' /proc/self/fd/9) == "$EUID:600:1" ]]
}

management_snapshot() {
    local config=/data/config.yaml
    [[ ! -e /proc/1/cwd/.env && ! -L /proc/1/cwd/.env ]] || return 1
    [[ ! -e /data/.b9r-management && ! -L /data/.b9r-management ]] || return 1
    management_lock_config -s && cat <&9
}

management_digest() {
    local digest
    digest=$(sha256sum) || return
    printf '%s\n' "${digest%% *}"
}

management_cleanup() {
    local result=$?
    trap - EXIT
    # Release any pre-commit lock before acquiring the current inode.
    exec 9<&-
    if [[ $installed == yes && $committed != yes ]]; then
        if management_lock_config -x && [[ $(management_digest <&9) == "$candidate" ]] &&
            mv -fT -- "$transaction/original" "$config"; then
            result=21
        else
            # A concurrent edit or storage failure must not destroy the backup.
            exit 22
        fi
    fi
    if [[ $committed == yes && -f $transaction/expected && ! -L $transaction/expected ]]; then
        exit "$result"
    fi
    rm -rf -- "$transaction"
    exit "$result"
}

# stdin: expected digest, probe-specific input, then the complete candidate.
config_apply() {
    local read_probe=$1 probe=$2 rewrite=${3-no} defer=${4-no}
    local config=/data/config.yaml transaction=/data/.b9r-management
    local original candidate current installed=no committed=no attempt
    IFS= read -r original && "$read_probe" || exit 20
    umask 077
    mkdir -- "$transaction" || exit 20
    trap management_cleanup EXIT
    trap 'exit 20' INT TERM HUP PIPE

    cat >"$transaction/next" &&
        candidate=$(management_digest <"$transaction/next") &&
        { [[ $defer != yes ]] || cp -p -- "$transaction/next" "$transaction/expected"; } &&
        management_lock_config -x &&
        [[ $(management_digest <&9) == "$original" ]] &&
        cp -p -- "$config" "$transaction/original" &&
        chown --reference="$config" "$transaction/next" || exit 20
    # Ignore ordinary signals over the atomic rename and bookkeeping only.
    trap '' INT TERM HUP
    mv -fT -- "$transaction/next" "$config" || exit 20
    installed=yes
    trap 'exit 20' INT TERM HUP PIPE
    exec 9<&-

    if [[ $probe == none ]]; then
        committed=yes
        exit 0
    fi
    for attempt in 1 2 3 4; do
        sleep 1
        if "$probe" && current=$(management_digest <"$config"); then
            if [[ ( $rewrite == yes && $current != "$candidate" ) ||
                ( $rewrite == no && $current == "$candidate" ) ]]; then
                committed=yes
                exit 0
            fi
        fi
    done
    exit 21
}

management_read_nothing() { :; }

management_apply() {
    config_apply management_read_nothing none no yes
}

management_finish() {
    local transaction=/data/.b9r-management
    [[ -d $transaction && ! -L $transaction && -f $transaction/original && ! -L $transaction/original &&
       -f $transaction/expected && ! -L $transaction/expected ]] || exit 20
    rm -rf -- "$transaction"
}

management_rollback() {
    local config=/data/config.yaml transaction=/data/.b9r-management
    [[ -d $transaction && ! -L $transaction && -f $transaction/original && ! -L $transaction/original &&
       -f $transaction/expected && ! -L $transaction/expected ]] || exit 20
    management_lock_config -x || exit 22
    sed -E 's/^(  secret-key: ).*$/\1"<management-secret>"/' "$transaction/expected" >"$transaction/expected.normalized" || exit 22
    if grep -Eq '^  server-id:' "$transaction/expected"; then
        sed -E 's/^(  secret-key: ).*$/\1"<management-secret>"/' "$config" >"$transaction/current.normalized" || exit 22
    else
        sed -E -e 's/^(  secret-key: ).*$/\1"<management-secret>"/' \
            -e '/^  server-id: [0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/d' \
            "$config" >"$transaction/current.normalized" || exit 22
    fi
    cmp -s -- "$transaction/expected.normalized" "$transaction/current.normalized" || exit 22
    mv -fT -- "$transaction/original" "$config" || exit 22
    exec 9<&-
    rm -rf -- "$transaction"
}

workspace_read_probe() {
    local count code key
    IFS= read -r count && [[ $count =~ ^[0-9]{1,6}$ ]] || return 1
    while (( count-- > 0 )); do
        read -r code key && [[ $code == 200 || $code == 401 ]] &&
            [[ $key =~ ^b9r-ws\.[a-zA-Z0-9_.-]+\.[0-9a-f]{64}\.[0-9a-f]{64}$ ]] || return 1
        checks+=("$code $key")
    done
}

workspace_inference_status() {
    local key=$1 response
    { exec 8<>/dev/tcp/127.0.0.1/8317; } 2>/dev/null || return 1
    {
        printf 'GET /v1/models HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n'
        if [[ -n $key ]]; then printf 'Authorization: Bearer %s\r\n' "$key"; fi
        printf '\r\n'
    } >&8 && IFS= read -rt 2 -u 8 response || response=
    exec 8>&-
    [[ $response =~ ^HTTP/1\.1\ ([0-9]{3})\  ]] || return 1
    printf '%s\n' "${BASH_REMATCH[1]}"
}

workspace_probe_keys() {
    local check
    [[ $(workspace_inference_status '') == 401 ]] || return 1
    for check in "${checks[@]}"; do
        [[ $(workspace_inference_status "${check#* }") == "${check%% *}" ]] || return 1
    done
}

workspace_apply() {
    local -a checks=()
    config_apply workspace_read_probe workspace_probe_keys
}
