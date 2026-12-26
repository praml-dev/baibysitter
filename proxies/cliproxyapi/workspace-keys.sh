# Sourced by the proxy adapter. No guest or provider credentials leave Docker
# except the private config snapshot used to prepare a compare-and-replace edit.

# $1: inspected workspace ID; $2: UID:GID. Read only this workspace's key on stdin.
proxy_deliver_workspace_key() {
    local id=$1 owner=$2
    proxy_engine 15s container exec --interactive --user 0 "$id" /bin/bash -eu -c '
        set +ax
        umask 077
        dir=/etc/b9r
        file=$dir/inference-key
        if [[ ! -e $dir && ! -L $dir ]]; then mkdir -m 755 -- "$dir"; fi
        [[ -d $dir && ! -L $dir && $(stat -c "%u:%a" -- "$dir") == 0:755 ]]
        if [[ -e $file || -L $file ]]; then [[ -f $file && ! -L $file ]]; fi
        temp=$(mktemp "$dir/.inference-key.XXXXXXXX")
        trap '\''rm -f -- "$temp"'\'' EXIT
        cat >"$temp"
        chown "$1" -- "$temp"
        if [[ -f $file && $(stat -c "%u:%g:%a" -- "$file") == "$1:600" ]] && cmp -s -- "$temp" "$file"; then
            exit 0
        fi
        mv -fT -- "$temp" "$file"
    ' b9r-key "$owner" >/dev/null 2>&1
}

# $1: name or full container ID; $2: required eligibility (yes/no).
# Store the validated container identity and delivery account, if eligible.
proxy_inventory_workspace() {
    local ws snapshot id name runtime owned running identity bridge extra
    ws=$1
    snapshot=$(proxy_engine 10s container inspect --format \
        '{{.Id}} {{.Name}} {{if eq (index .Config.Labels "dev.baibysitter.runtime") "builtin"}}builtin{{else}}{{.HostConfig.Runtime}}{{end}} {{index .Config.Labels "dev.baibysitter.managed"}} {{.State.Running}}{{with index .Config.Labels "dev.baibysitter.shell-user"}} {{.}}{{end}}{{with index .NetworkSettings.Networks "b9r-workspaces"}} {{.NetworkID}}{{end}}' "$ws") || return
    read -r id name runtime owned running identity bridge extra <<<"$snapshot"
    name=${name#/}
    if [[ ! $id =~ ^[0-9a-f]{64}$ || ! $name =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ ||
          $owned != true || ( $runtime != builtin && $runtime != sysbox-runc && $runtime != runsc ) ]]; then
        [[ $2 == no ]]; return
    fi
    if [[ $running == true && $bridge == "$network" && -z $extra &&
          $identity =~ ^[a-z_][a-z0-9_-]{0,31}:([1-9][0-9]{0,9}):([1-9][0-9]{0,9})$ &&
          $identity != root:* ]]; then
        accounts["$id"]=${BASH_REMATCH[1]}:${BASH_REMATCH[2]}
    elif [[ $2 == yes ]]; then
        return 1
    else
        running=false
    fi
    printf '%s %s %s\n' "$id" "$name" "$running" >>"$work/inventory"
}

# $1: sync (all eligible), issue (new workspace), or revoke (before removal).
# $2: immutable workspace ID for issue/revoke. Caller holds the workspace lock;
# config_apply separately fences both management and out-of-process config writes.
proxy_workspace_update() (
    set +ax
    local mode=$1 target=${2-} network settings work snapshot_script digest names ws rc=0 id
    local +x key
    local -A accounts=()
    source "$proxy_dir/management.sh"
    proxy_require_data_volume && proxy_require_config_layout workspace || return
    network=$(proxy_engine 10s network inspect --format \
        '{{if and (eq .Name "b9r-workspaces") (eq .Scope "local") (eq .Driver "bridge") (eq (index .Labels "dev.baibysitter.network") "workspace")}}{{.Id}}{{end}}' \
        b9r-workspaces) || return
    settings=$(proxy_engine 10s container inspect --format \
        '{{range $name, $net := .NetworkSettings.Networks}}{{println $name $net.NetworkID}}{{end}}' "$proxy_id") || return
    if [[ ! $network =~ ^[0-9a-f]{64}$ || $settings != "b9r-workspaces $network" ]]; then
        proxy_error 'workspace keys require the managed local Docker bridge'; return
    fi
    if ! python3 -c 'import yaml' >/dev/null 2>&1; then
        proxy_error 'workspace keys require Python 3 with PyYAML (python3-yaml on Debian/Ubuntu)'; return
    fi

    umask 077
    work=$(mktemp -d /tmp/b9r-workspace-keys.XXXXXXXX) || return
    trap 'rm -rf -- "$work"' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    : >"$work/inventory"
    case $mode in
        sync)
            names=$(proxy_engine 10s container ls --all --filter 'label=dev.baibysitter.managed=true' --format '{{.Names}}') || return
            if [[ -n $names ]]; then
                while IFS= read -r ws; do proxy_inventory_workspace "$ws" no || return; done <<<"$names"
            fi ;;
        issue)
            proxy_inventory_workspace "$target" yes || { proxy_error 'new workspace is not eligible for an inference key'; return; } ;;
        revoke) ;;
        *) return 2 ;;
    esac
    snapshot_script=$(<"$proxy_dir/config-apply.sh")
    if ! proxy_engine 10s container exec "$proxy_id" /bin/bash -c "$snapshot_script"$'\nmanagement_snapshot' \
        >"$work/current" 2>/dev/null ||
        ! python3 "$proxy_dir/config-edit.py" "$mode" "$work/current" "$work/inventory" "$target" \
            "$work/records" "$work/probes" >"$work/next"; then
        proxy_error 'cannot safely edit /data/config.yaml; no workspace keys changed'; return
    fi
    if ! cmp -s "$work/current" "$work/next"; then
        digest=$(sha256sum <"$work/current") || return
        { printf '%s\n' "${digest%% *}"; cat "$work/probes" "$work/next"; } |
            proxy_engine 50s container exec --interactive "$proxy_id" timeout -k 8s 35s \
                /bin/bash -c "$snapshot_script"$'\nworkspace_apply' >/dev/null 2>&1 || rc=$?
        case "$rc" in
            0) ;;
            20) proxy_error 'config changed or could not be staged; no workspace keys changed'; return ;;
            21) proxy_error 'inference key reload failed; previous configuration restored'; return ;;
            *) proxy_error "workspace key update did not complete (exit $rc); inspect /data/.b9r-management in the proxy volume before retrying"; return ;;
        esac
    fi
    # The config is the source of truth. If delivery is interrupted, setup will
    # install the same key on retry, not rotate it or leave an untracked key.
    while read -r id key; do
        if ! proxy_deliver_workspace_key "$id" "${accounts[$id]}" <<<"$key"; then
            proxy_error "could not deliver the inference key to workspace ${id:0:12}; rerun b9r llm-proxy setup"; return
        fi
    done <"$work/records"
)

# Invoked only by real create/rm, never by probe workspaces. An absent service
# is normal for creation. A retained config volume can still contain keys, so
# do not remove a workspace until they can be revoked against the running proxy.
proxy_workspace_change() {
    local mode=$1 id=$2 lock_fd volumes
    [[ $id =~ ^[0-9a-f]{64}$ ]] || return 2
    proxy_endpoint=$(proxy_local_endpoint) || return
    [[ -n $proxy_endpoint ]] || return 0
    exec {lock_fd}<"$proxy_dir" || return
    flock -n "$lock_fd" || { proxy_error 'another proxy operation is in progress'; return; }
    proxy_require_no_replacement && proxy_inspect || return
    if [[ $proxy_state == missing ]]; then
        [[ $mode == revoke ]] || return 0
        volumes=$(proxy_engine 10s volume ls --format '{{.Name}}') || return
        if ! grep -Fxq "$proxy_volume" <<<"$volumes"; then return 0; fi
    fi
    if [[ $proxy_state != running ]]; then
        proxy_error 'start the configured proxy with b9r llm-proxy setup and retry'; return
    fi
    proxy_workspace_update "$mode" "$id"
}
