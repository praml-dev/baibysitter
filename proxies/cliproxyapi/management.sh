# Shared CLIProxyAPI layout checks and setup-time management config updates.
proxy_require_config_layout() {
    local snapshot entry
    local -a fields
    snapshot=$(proxy_engine engine_proxy_config_record "$proxy_id") || return
    mapfile -t fields <<<"$snapshot"
    if [[ "${fields[0]-}" != "/CLIProxyAPI/CLIProxyAPI" || "${fields[1]-}" != '["--config","/data/config.yaml"]' ]]; then
        proxy_error 'unsupported CLIProxyAPI launch command'; return
    fi
    case "${fields[2]-}" in
        ''|host|container:*|ns:*) proxy_error 'unsupported proxy network mode'; return ;;
    esac
    for entry in "${fields[@]:3}"; do
        [[ -z ${entry#*=} ]] && continue
        case "${entry%%=*}" in
            MANAGEMENT_PASSWORD|MANAGEMENT_STATIC_PATH|HOME_JWT|home_jwt|PGSTORE_DSN|pgstore_dsn|\
            GITSTORE_GIT_URL|gitstore_git_url|OBJECTSTORE_ENDPOINT|objectstore_endpoint)
                proxy_error 'unsupported CLIProxyAPI environment override'; return ;;
        esac
    done
}

# Read the current config with a no-network helper. Returns 3 when a new
# proxy has no data volume yet; callers may treat that as the disabled template.
proxy_management_snapshot() {
    local destination=$1 owner names image apply_script
    if ! python3 -c 'import yaml' >/dev/null 2>&1; then
        proxy_error 'proxy setup requires Python 3 with PyYAML (python3-yaml on Debian/Ubuntu)'
        return
    fi
    if [[ $proxy_state != missing ]]; then
        proxy_require_data_volume && proxy_require_config_layout || return
        image=$(proxy_engine engine_proxy_container_image "$proxy_id") || return
    else
        if ! owner=$(proxy_engine engine_proxy_volume_owner "$proxy_volume" 2>/dev/null); then
            names=$(proxy_engine engine_proxy_volume_names) || return
            if grep -Fxq -- "$proxy_volume" <<<"$names"; then
                proxy_error 'could not inspect the existing data volume'
                return
            fi
            return 3
        fi
        [[ $owner == cliproxyapi ]] || { proxy_error "volume $proxy_volume is already in use"; return; }
        image=$proxy_image
    fi
    [[ $image =~ ^(sha256:)?[0-9a-f]{64}$ || $image == "$proxy_image" ]] || {
        proxy_error 'could not identify the proxy image for config staging'; return;
    }
    apply_script=$(<"$proxy_dir/config-apply.sh")
    proxy_engine engine_proxy_data_run 30s "$proxy_volume" "$image" false \
        -c "$apply_script"proxy_management_configure() {
    set +ax
    local password=$1 work apply_script image digest status=0
    local +x password
    local LC_ALL=C
    if ! python3 -c 'import yaml' >/dev/null 2>&1; then
        proxy_error 'proxy setup requires Python 3 with PyYAML (python3-yaml on Debian/Ubuntu)'; return
    fi
    if [[ $proxy_state != missing ]]; then
        proxy_require_data_volume && proxy_require_config_layout || return
        image=$(proxy_engine engine_proxy_container_image "$proxy_id") || return
    else
        image=$proxy_image
    fi
    [[ $image =~ ^(sha256:)?[0-9a-f]{64}$ || $image == "$proxy_image" ]] || {
        proxy_error 'could not identify the proxy image for config staging'; return;
    }

    umask 077
    work=$(mktemp -d /tmp/b9r-proxy-setup.XXXXXXXX) || return
    apply_script=$(<"$proxy_dir/config-apply.sh")
    if ! proxy_engine engine_proxy_data_run 30s "$proxy_volume" "$image" false \
        -c "$apply_script"$'\nmanagement_snapshot' >"$work/current" 2>/dev/null; then
        rm -rf -- "$work"
        proxy_error 'cannot read /data/config.yaml; management settings were not changed'; return
    fi
    if ! python3 "$proxy_dir/config-edit.py" management "$work/current" <<<"$password" >"$work/next"; then
        rm -rf -- "$work"
        proxy_error 'cannot safely edit /data/config.yaml; management settings were not changed'; return
    fi
    digest=$(sha256sum <"$work/current") || { rm -rf -- "$work"; return 1; }
    { printf '%s\n' "${digest%% *}"; cat "$work/next"; } |
        proxy_engine engine_proxy_data_run 50s "$proxy_volume" "$image" true \
            -c "$apply_script"$'\nmanagement_replace' >/dev/null 2>&1 || status=$?
    rm -rf -- "$work"
    if (( status != 0 )); then
        proxy_error 'management settings could not be saved safely; inspect the proxy config before retrying'
        return 1
    fi
}
\nmanagement_snapshot' >"$destination" 2>/dev/null || {
        proxy_error 'cannot read /data/config.yaml; management settings were not changed'
        return 1
    }
}

# Prints enabled or disabled without exposing the configured password.
proxy_management_state() {
    local work state status=0
    work=$(mktemp -d /tmp/b9r-proxy-state.XXXXXXXX) || return
    proxy_management_snapshot "$work/current" || status=$?
    if (( status == 3 )); then
        rm -rf -- "$work"
        printf 'disabled\n'
        return 0
    fi
    if (( status == 0 )); then
        state=$(python3 "$proxy_dir/config-edit.py" management-status "$work/current") || status=$?
    fi
    rm -rf -- "$work"
    (( status == 0 )) || { proxy_error 'cannot safely inspect /data/config.yaml'; return 1; }
    printf '%s\n' "$state"
}

# Prints the first configured inference key for an internal, non-logged model query.
proxy_management_client_key() {
    local work key status=0
    work=$(mktemp -d /tmp/b9r-proxy-key.XXXXXXXX) || return
    proxy_management_snapshot "$work/current" || status=$?
    if (( status == 0 )); then
        key=$(python3 "$proxy_dir/config-edit.py" client-key "$work/current") || status=$?
    fi
    rm -rf -- "$work"
    (( status == 0 )) || { proxy_error 'cannot safely read a proxy API key for model discovery'; return 1; }
    printf '%s\n' "$key"
}

# $1: password (empty disables management). Config is staged before service start.
proxy_management_configure() {
    set +ax
    local password=$1 work apply_script image digest status=0
    local +x password
    local LC_ALL=C
    if ! python3 -c 'import yaml' >/dev/null 2>&1; then
        proxy_error 'proxy setup requires Python 3 with PyYAML (python3-yaml on Debian/Ubuntu)'; return
    fi
    if [[ $proxy_state != missing ]]; then
        proxy_require_data_volume && proxy_require_config_layout || return
        image=$(proxy_engine engine_proxy_container_image "$proxy_id") || return
    else
        image=$proxy_image
    fi
    [[ $image =~ ^(sha256:)?[0-9a-f]{64}$ || $image == "$proxy_image" ]] || {
        proxy_error 'could not identify the proxy image for config staging'; return;
    }

    umask 077
    work=$(mktemp -d /tmp/b9r-proxy-setup.XXXXXXXX) || return
    apply_script=$(<"$proxy_dir/config-apply.sh")
    if ! proxy_engine engine_proxy_data_run 30s "$proxy_volume" "$image" false \
        -c "$apply_script"$'\nmanagement_snapshot' >"$work/current" 2>/dev/null; then
        rm -rf -- "$work"
        proxy_error 'cannot read /data/config.yaml; management settings were not changed'; return
    fi
    if ! python3 "$proxy_dir/config-edit.py" management "$work/current" <<<"$password" >"$work/next"; then
        rm -rf -- "$work"
        proxy_error 'cannot safely edit /data/config.yaml; management settings were not changed'; return
    fi
    digest=$(sha256sum <"$work/current") || { rm -rf -- "$work"; return 1; }
    { printf '%s\n' "${digest%% *}"; cat "$work/next"; } |
        proxy_engine engine_proxy_data_run 50s "$proxy_volume" "$image" true \
            -c "$apply_script"$'\nmanagement_replace' >/dev/null 2>&1 || status=$?
    rm -rf -- "$work"
    if (( status != 0 )); then
        proxy_error 'management settings could not be saved safely; inspect the proxy config before retrying'
        return 1
    fi
}
