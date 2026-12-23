# Checks shared by the explicit management command and workspace key updates.
proxy_require_config_layout() {
    local launch image pinned setting entry
    launch=$(proxy_engine 10s container inspect --format \
        '{{.Path}}{{println}}{{json .Args}}' "$proxy_id") || return
    image=$(proxy_engine 10s container inspect --format '{{.Image}}' "$proxy_id") || return
    pinned=$(proxy_engine 10s image inspect --format '{{.Id}}' "$proxy_image") || return
    if [[ ! ${image#sha256:} =~ ^[0-9a-f]{64}$ || ${image#sha256:} != "${pinned#sha256:}" ]]; then
        proxy_error "config updates require the standard command and pinned CLIProxyAPI $B9R_DEFAULT_CLIPROXY_VERSION image"; return
    fi
    if [[ $launch != $'/CLIProxyAPI/CLIProxyAPI\n["--config","/data/config.yaml"]' ]]; then
        if [[ ${1-} != workspace ]] || ! proxy_check_entrypoint; then
            proxy_error 'unsupported CLIProxyAPI launch command'; return
        fi
    fi
    setting=$(proxy_engine 10s container inspect --format '{{.HostConfig.NetworkMode}}' "$proxy_id") || return
    case "$setting" in
        ''|host|container:*|ns:*) proxy_error 'unsupported proxy network mode'; return ;;
    esac
    setting=$(proxy_engine 10s container inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$proxy_id") || return
    # Compare in memory only. An upstream password override also bypasses allow-remote.
    while IFS= read -r entry; do
        [[ -z ${entry#*=} ]] && continue
        case "${entry%%=*}" in
            MANAGEMENT_PASSWORD|MANAGEMENT_STATIC_PATH|HOME_JWT|home_jwt|PGSTORE_DSN|pgstore_dsn|\
            GITSTORE_GIT_URL|gitstore_git_url|OBJECTSTORE_ENDPOINT|objectstore_endpoint)
                proxy_error 'unsupported CLIProxyAPI environment override'; return ;;
        esac
    done <<<"$setting"
}

proxy_management_show_bind() {
    local bindings endpoint
    bindings=$(proxy_ports .HostConfig.PortBindings) || return
    if [[ -z $bindings ]]; then
        printf 'Current host bind: none (no published port).\n' >&"$tty_fd"
        printf 'Warning: the dashboard is not accessible through a host port. Management enable does not publish ports.\n' >&"$tty_fd"
        if endpoint=$(proxy_local_endpoint 2>/dev/null) && [[ -n $endpoint ]]; then
            printf 'For host browser access, explicitly run: b9r llm-proxy publish\n' >&"$tty_fd"
        fi
        return 0
    fi
    if [[ ! $bindings =~ ^([0-9.]+:[0-9]+)\ -\>\ 8317/tcp$ ]]; then
        proxy_error 'expected one IPv4 host bind for port 8317 or no host bind'; return
    fi
    printf 'Current host bind: %s\n' "${BASH_REMATCH[1]}" >&"$tty_fd"
    if [[ $bindings != 127.* ]]; then
        printf 'Warning: enabling management can expose the dashboard and API outside loopback on this bind.\n' >&"$tty_fd"
    fi
}

proxy_management_enable() (
    # Even inherited allexport/xtrace must not expose the password.
    set +ax
    local lock_fd tty_fd work remote original apply_script status=0
    local +x management_password management_confirm
    local LC_ALL=C
    if ! { exec {tty_fd}<>/dev/tty; } 2>/dev/null || [[ ! -t $tty_fd ]]; then
        proxy_error 'management enable requires an interactive terminal'; return
    fi
    if ! python3 -c 'import bcrypt, yaml' >/dev/null 2>&1; then
        proxy_error 'management enable requires Python 3 with bcrypt and PyYAML. On Debian/Ubuntu, run: sudo apt install python3-bcrypt python3-yaml'; return
    fi

    exec {lock_fd}<"$proxy_dir" || return
    flock -n "$lock_fd" || { proxy_error 'another proxy operation is in progress'; return; }
    proxy_require_no_rebind && proxy_inspect || return
    if [[ $proxy_state != running ]]; then
        proxy_error 'management enable requires a running managed proxy; run b9r llm-proxy setup first'; return
    fi
    proxy_require_data_volume && proxy_require_config_layout && proxy_management_show_bind || return

    umask 077
    work=$(mktemp -d /tmp/b9r-proxy.XXXXXXXX) || return
    trap 'rm -rf -- "$work"' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    apply_script=$(<"$proxy_dir/config-apply.sh")
    if ! proxy_engine 10s container exec "$proxy_id" /bin/bash -c "$apply_script"$'\nmanagement_snapshot' \
        >"$work/current" 2>/dev/null ||
        ! remote=$(python3 "$proxy_dir/config-edit.py" check "$work/current"); then
        proxy_error 'cannot safely edit the existing /data/config.yaml; no changes made'; return
    fi
    printf 'CLIProxyAPI allow-remote: %s -> true on confirmation. The host bind will not change.\n' "$remote" >&"$tty_fd"
    printf 'Warning: all clients that can reach the proxy, including workspaces on the shared bridge, can access the dashboard page and attempt API login.\n' >&"$tty_fd"

    printf 'New management password (empty to cancel): ' >&"$tty_fd"
    if ! IFS= read -rs -u "$tty_fd" management_password || [[ -z $management_password ]]; then
        printf '\n' >&"$tty_fd"
        proxy_error 'management enable cancelled'; return
    fi
    printf '\n' >&"$tty_fd"
    if [[ ${#management_password} -gt 72 || $management_password == *[![:print:]]* ||
          $management_password == ' '* || $management_password == *' ' ]]; then
        proxy_error 'use 1–72 printable ASCII characters without leading or trailing spaces'; return
    fi
    printf 'Confirm management password: ' >&"$tty_fd"
    if ! IFS= read -rs -u "$tty_fd" management_confirm || [[ $management_password != "$management_confirm" ]]; then
        printf '\n' >&"$tty_fd"
        proxy_error 'management password not confirmed; no changes made'; return
    fi
    printf '\n' >&"$tty_fd"
    exec {tty_fd}>&-
    unset management_confirm

    if ! python3 "$proxy_dir/config-edit.py" render "$work/current" \
        <<<"$management_password" >"$work/next"; then
        proxy_error 'could not prepare management settings; no changes made'; return
    fi
    original=$(sha256sum <"$work/current") || return
    # The password and candidate enter the container on stdin only. Never display
    # the response body, the engine transcript or any config file on errors.
    { printf '%s\n' "${original%% *}" "$management_password"; cat "$work/next"; } |
        proxy_engine 50s container exec --interactive "$proxy_id" timeout -k 8s 35s \
            /bin/bash -c "$apply_script"$'\nmanagement_apply' >/dev/null 2>&1 || status=$?
    unset management_password
    case "$status" in
        0) printf 'Management password set. Dashboard path: /management.html (same port as inference).\n' ;;
        20) proxy_error 'config changed or could not be staged; no changes made' ;;
        21) proxy_error 'management did not apply; previous configuration restored' ;;
        22) proxy_error 'could not safely roll back; inspect /data/.b9r-management/original in the proxy volume' ;;
        *) proxy_error "management operation did not complete (exit $status); check proxy status and whether /data/.b9r-management remains before retrying" ;;
    esac
)
