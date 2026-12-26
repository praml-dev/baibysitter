#!/usr/bin/env bash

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

# $1: canonical Dockerfile path. Stage the images/ context and sibling skel/
# without sending the rest of the checkout to the engine.
engine_build_catalog_image() (
    local images=${1%/*/*} recipe=${1##*/} image_id context
    local options=()
    image_id=${1%/*}
    image_id=${image_id##*/}
    context=$(mktemp -d) || return
    trap 'rm -rf -- "$context"' EXIT
    cp -a -- "$images/." "$context/" || return
    cp -a -- "$images/../skel" "$context/skel" || return
    IFS=$' \t\n' read -r -d '' -a options <<<"${B9R_CREATE_ARGS-}" || :
    engine_build_with_progress --file "$context/$image_id/$recipe" "${options[@]}" "$context"
)

# $1: name; $2: runtime (empty for engine default); $3: ownership label key;
# $4: image reference; optional $5: network ID, $6: shell account LOGIN:UID:GID,
# $7: canonical workspace image ID.
# Prints the stopped container ID.
engine_create_container() {
    local options=(--name "$1" --label "$3=true")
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

# $1: container name; $2: ownership label key. Prints the full ID, runtime,
# and label value (empty if absent) on one space-separated line.
engine_container_metadata() {
    local format metadata id runtime_name managed
    printf -v format '{{.Id}} %s {{index .Config.Labels "%s"}}' "$engine_runtime_format" "$2"
    metadata=$("$engine_command" inspect --type container --format "$format" "$1") || return
    read -r id runtime_name managed <<<"$metadata"
    [[ $id =~ ^[0-9a-f]{64}$ ]] || return 1
    printf '%s %s %s\n' "$id" "$runtime_name" "$managed"
}

# $1: container ID; $2: login; $3: UID; $4: primary GID.
# Provisions the account only in a newly created workspace.
engine_provision_workspace_user() {
    timeout --foreground --kill-after=2s 15s "$engine_command" exec --user 0 "$1" /bin/sh -eu -c '
        home=/home/$1
        if [ -e "$home" ] || [ -L "$home" ]; then
            printf "Workspace home already exists: %s\n" "$home" >&2
            exit 1
        fi
        groupadd --gid "$3" -- "$1"
        useradd --uid "$2" --gid "$3" --home-dir "$home" --create-home \
            --shell /bin/bash --no-log-init -- "$1"
    ' b9r-account "$2" "$3" "$4"
}

# $1: inspected workspace ID. Prints the provisioned shell account LOGIN:UID:GID, if any.
engine_workspace_shell_user() {
    "$engine_command" inspect --type container --format \
        '{{with index .Config.Labels "dev.baibysitter.shell-user"}}{{.}}{{end}}' "$1"
}

# $1: inspected workspace ID. Prints the recorded catalog ID, if any.
engine_workspace_image_id() {
    "$engine_command" inspect --type container --format \
        '{{with index .Config.Labels "dev.baibysitter.image"}}{{.}}{{end}}' "$1"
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
    while (( SECONDS < deadline )); do
        remaining=$((deadline - SECONDS))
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
    "$engine_command" logs --tail 40 "$1"
}

# $1: container ID. Forcibly removes it and suppresses engine stdout;
# the caller must check ownership beforehand.
engine_remove_container() {
    "$engine_command" rm --force "$1" >/dev/null
}
