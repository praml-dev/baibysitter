#!/usr/bin/env bash

# Populate the caller's command array for the selected connection.
engine_cli_args() { engine_cli=("$engine_command"); }

# By default there is no system socket for managed proxy publication.
engine_standard_local_endpoint() { :; }

# No arguments. Reports the $engine_command info failure to stderr and returns 2.
engine_info_error() {
    printf 'b9r: %s info failed for this user. Check the engine and its access permissions before retrying.\n' "$engine_command" >&2
    return 2
}

# Args: flags for the selected engine's info command. Forwards its output and
# normalizes a command failure to status 2.
engine_info() {
    "$engine_command" info "$@" || engine_info_error
}

# Args: build arguments for the selected engine. Streams progress to stderr
# and prints the bare image ID from a separate file.
engine_build_with_progress() (
    local scratch image
    scratch=$(mktemp -d) || return
    trap 'rm -rf -- "$scratch"' EXIT
    "$engine_command" build --iidfile "$scratch/image-id" "$@" >&2 || return
    if [[ -f $scratch/image-id ]]; then image=$(<"$scratch/image-id"); fi
    if [[ ! ${image-} =~ ^(sha256:)?[0-9a-f]{64}$ ]]; then
        printf 'b9r: %s did not return an image ID.\n' "$engine_command" >&2
        return 1
    fi
    printf '%s\n' "${image#sha256:}"
)

# $1: canonical Dockerfile path. Share the images/ context across recipes.
engine_build_catalog_image() {
    local options=()
    IFS=$' \t\n' read -r -d '' -a options <<<"${B9R_CREATE_ARGS-}" || :
    engine_build_with_progress --file "$1" "${options[@]}" "${1%/*/*}"
}

# $1: name; $2: runtime (empty for engine default); $3: ownership label key;
# $4: image reference; optional $5: network ID, $6: shell account LOGIN:UID:GID,
# $7: canonical workspace image ID (or empty); $8: workspace environment file.
# Prints the stopped container ID.
engine_create_container() {
    local options=(--name "$1" --label "$3=true" --env-file "$8")
    if [[ -n $2 ]]; then
        options+=(--runtime "$2")
    else
        options+=(--label dev.baibysitter.runtime=builtin)
    fi
    if [[ -n ${5-} ]]; then options+=(--network "$5"); fi
    if [[ -n ${6-} ]]; then
        options+=(--label "dev.baibysitter.shell-user=$6")
        if [[ $1 =~ ^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$ ]]; then
            options+=(--hostname "$1")
        fi
    fi
    if [[ -n ${7-} ]]; then options+=(--label "dev.baibysitter.image=$7"); fi
    "$engine_command" create "${options[@]}" "$4"
}

# $1: container ID. Starts it with stdout suppressed; does not check readiness.
engine_start_container() {
    "$engine_command" start "$1" >/dev/null
}

# Name, ownership label key, and optional named metadata field.
# Prints ID, runtime and ownership on one line, followed by any extra fields.
engine_container_metadata() {
    local format extra=
    case ${3-} in
        '') ;;
        shell-user) extra='{{with index .Config.Labels "dev.baibysitter.shell-user"}}{{.}}{{end}}' ;;
        image) extra='{{with index .Config.Labels "dev.baibysitter.image"}}{{.}}{{end}}' ;;
        network) printf -v extra '{{.State.Status}} {{with index .NetworkSettings.Networks "%s"}}{{.NetworkID}}{{end}}' "$engine_workspace_network_name" ;;
        *) return 2 ;;
    esac
    printf -v format '{{.Id}} %s {{eq (index .Config.Labels "%s") "true"}}' "$engine_runtime_format" "$2"
    if [[ -n $extra ]]; then format+="{{println}}$extra"; fi
    "$engine_command" inspect --type container --format "$format" "$1"
}

# $1: container ID; $2: login; $3: UID; $4: primary GID.
# Provisions the account only in a newly created workspace.
engine_provision_workspace_user() {
    timeout --foreground --kill-after=2s 15s "$engine_command" exec --user 0 "$1" \
        /usr/local/bin/b9r-provision-user "$2" "$3" "$4"
}

# $1: ownership label key. Prints one name per line for matching containers
# (label value true), including stopped containers.
engine_list_containers() {
    "$engine_command" ps --all --filter "label=$1=true" --format '{{.Names}}'
}

# $1: timeout in seconds; $2: container ID; $3 onward: command and arguments.
# Returns 0 on a successful probe or 124 at the deadline; discards probe output.
engine_wait_for_command() {
    local deadline=$((SECONDS + $1)) id=$2 remaining
    shift 2
    while (( (remaining = deadline - SECONDS) > 0 )); do
        if timeout --foreground --kill-after=2s "${remaining}s" \
            "$engine_command" exec "$id" "$@" >/dev/null 2>&1; then
            return 0
        fi
        if (( SECONDS < deadline )); then sleep 1; fi
    done
    return 124
}

# $1: new workspace ID. Ask the guest supervisor for its bounded DinD result.
engine_workspace_dind_status() {
    timeout --foreground --kill-after=2s 65s "$engine_command" exec --user 0 "$1" \
        /usr/local/bin/b9r-dind status
}

# $1: container ID; $2: user (empty for default); $3: TTY flag (true/false);
# $4 onward: command and arguments. Replaces the shell with the engine client,
# which forwards the command's streams and exit status on normal execution.
engine_run_command() {
    local id=$1 user=$2 tty=$3
    shift 3
    local options=(--interactive)
    if [[ -n $user ]]; then options+=(--user "$user"); fi
    if [[ $tty == true ]]; then options+=(--tty); fi
    exec "$engine_command" exec "${options[@]}" "$id" "$@"
}

# $1: container ID. Streams the last 40 log lines through the engine client.
engine_container_logs() {
    engine_with_timeout "${2-}" logs --tail 40 "$1"
}

# $1: container ID. Forcibly removes it and suppresses engine stdout;
# the caller must check ownership beforehand.
engine_remove_container() {
    engine_with_timeout "${2-}" rm --force "$1" >/dev/null
}

# Container inspection and lifecycle primitives; ownership is the caller's responsibility.
engine_container_name() { "$engine_command" inspect --type container --format '{{.Name}}' "$1"; }
engine_container_state() { "$engine_command" inspect --type container --format '{{.State.Status}}' "$1"; }
engine_container_id() { "$engine_command" inspect --type container --format '{{.Id}}' "$1"; }
engine_stop_container() { "$engine_command" stop "$1" >/dev/null; }
engine_rename_container() { "$engine_command" rename "$1" "$2"; }
engine_find_container_name() { "$engine_command" ps --all --filter "name=^/$1$" --format '{{.ID}}'; }

# Return 0 if an ID exists, 1 if absent, 2 if the engine query failed.
engine_container_exists() {
    local rows
    rows=$("$engine_command" ps --all --no-trunc --filter "id=$1" --format '{{.ID}}') || return 2
    [[ -n $rows ]] && return 0 || return 1
}

engine_pull_image() { engine_with_timeout "${2-}" pull "$1"; }
engine_image_id() { "$engine_command" image inspect --format '{{.Id}}' "$1"; }

# Managed workspaces with a recorded recipe, for post-update rebuild advice.
engine_list_rebuildable_workspaces() {
    timeout --kill-after=1s 5s "$engine_command" ps --all \
        --filter "label=$1=true" --filter label=dev.baibysitter.image --format '{{.Names}}'
}

# Private CLI dispatch for operations which optionally need a bounded call.
engine_with_timeout() {
    local duration=$1
    shift
    if [[ -n $duration ]]; then
        timeout --foreground --kill-after=5s "$duration" "$engine_command" "$@"
    else
        "$engine_command" "$@"
    fi
}

# Image availability and streaming archive, optionally bounded.
engine_image_available() { engine_with_timeout "${2-}" image inspect "$1" >/dev/null; }
engine_save_image() { engine_with_timeout "${2-}" image save "$1"; }

# Run a command in an existing container, with a timeout and optional stdin.
# CONTAINER DURATION INTERACTIVE COMMAND [ARG...]
engine_exec_bounded() {
    local id=$1 duration=$2 interactive=$3
    shift 3
    local options=()
    if [[ $interactive == true ]]; then options+=(--interactive); fi
    engine_with_timeout "$duration" exec "${options[@]}" "$id" "$@"
}
