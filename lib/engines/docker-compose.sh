#!/usr/bin/env bash

# Minimum version supports gw_priority, needed by services on both managed bridges.
engine_compose_min_version=2.33.1

# $1: optional pinned socket; $2: overall command timeout; remaining args are
# private Compose CLI arguments. Do not honor ambient COMPOSE_* settings.
engine_compose_cli() (
    local socket=$1 duration=$2 variable
    local -a engine_cli
    shift 2
    for variable in "${!COMPOSE_@}"; do unset "$variable"; done
    engine_cli_args "$socket"
    timeout --foreground --kill-after=5s "$duration" "${engine_cli[@]}" compose "$@"
)

# Optional socket. Prints the installed CLI plugin version; no daemon probe.
engine_compose_version() {
    engine_compose_cli "${1-}" 10s version --short
}

# $1: plugin version. Accept release versions with optional build metadata.
engine_compose_version_supported() {
    local major minor patch min_major min_minor min_patch
    IFS=. read -r min_major min_minor min_patch <<<"$engine_compose_min_version"
    [[ $1 =~ ^v?([0-9]{1,6})\.([0-9]{1,6})\.([0-9]{1,6})(\+[a-zA-Z0-9._~-]+)?$ ]] || return 1
    major=$((10#${BASH_REMATCH[1]}))
    minor=$((10#${BASH_REMATCH[2]}))
    patch=$((10#${BASH_REMATCH[3]}))
    (( major > min_major || (major == min_major &&
       (minor > min_minor || (minor == min_minor && patch >= min_patch))) ))
}

# Optional socket. Fail explicitly rather than falling back to legacy compose.
engine_require_compose() {
    local version
    if version=$(engine_compose_version "${1-}" 2>/dev/null) &&
        engine_compose_version_supported "$version"; then
        return 0
    fi
    printf 'b9r: Docker Compose %s or newer is required (found %s). Run b9r setup --component compose.\n' \
        "$engine_compose_min_version" "${version:-unavailable}" >&2
    return 1
}

# $1: socket (empty selects the current context); $2: absolute trusted Compose
# file; $3: explicit project name; $4: command timeout; remaining args private.
# Resolve relative paths against the file, never the caller's working directory.
engine_compose_project() {
    local socket=$1 file=$2 project=$3 duration=$4 directory
    shift 4
    if [[ $file != /* || ! -f $file || ! $project =~ ^[a-z0-9][a-z0-9_-]*$ ]]; then
        printf 'b9r: invalid Compose file or project name.\n' >&2
        return 2
    fi
    directory=${file%/*}
    engine_require_compose "$socket" || return
    engine_compose_cli "$socket" "$duration" --project-name "$project" \
        --project-directory "${directory:-/}" --file "$file" --env-file /dev/null "$@"
}

# SOCKET FILE PROJECT. Validate a trusted declaration without changing resources.
engine_compose_config() {
    engine_compose_project "$1" "$2" "$3" 15s config --quiet
}

# SOCKET FILE PROJECT SERVICE WAIT_SECONDS. Reconcile only the selected service.
# The caller owns resource/bridge checks and must declare a meaningful healthcheck.
# Allow a bounded additional 300 seconds for image pulls/builds and reconciliation.
engine_compose_up() {
    local service=$4 wait=$5
    if [[ ! $service =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ || ! $wait =~ ^[1-9][0-9]{0,3}$ ]]; then
        printf 'b9r: invalid Compose service or wait timeout.\n' >&2
        return 2
    fi
    engine_compose_project "$1" "$2" "$3" "$((wait + 300))s" \
        up --detach --no-deps --wait --wait-timeout "$wait" "$service"
}

# FILE NAME RUNTIME IMAGE SHELL_USER RECIPE. Each workspace has its own
# Compose project; the full digest preserves distinct user-chosen names.
engine_compose_workspace() {
    local file=$1 name=$2 runtime=$3 image=$4 user=$5 recipe=$6 project hostname=
    project=$(printf '%s' "$name" | sha256sum) || return
    project="b9r-ws-${project%% *}"
    if [[ $name =~ ^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$ ]]; then hostname=$name; fi
    B9R_WS_NAME=$name B9R_WS_RUNTIME=$runtime B9R_WS_IMAGE=$image \
        B9R_WS_USER=$user B9R_WS_RECIPE=$recipe B9R_WS_HOSTNAME=$hostname \
        engine_compose_project '' "$file" "$project" 360s up --detach --no-deps --no-build --force-recreate workspace >&2 || return
    engine_container_id "$name"
}
