#!/usr/bin/env bash

engine_info_error() {
    printf 'b9r: %s info failed for this user. Check the engine and its access permissions before retrying.\n' "$engine_command" >&2
    return 2
}

engine_info() {
    "$engine_command" info "$@" || engine_info_error
}

engine_create_container() {
    local options=(--name "$1" --label "$3=true")
    if [[ -n $2 ]]; then
        options+=(--runtime "$2")
    else
        options+=(--label dev.baibysitter.runtime=builtin)
    fi
    "$engine_command" create "${options[@]}" "$4"
}

engine_start_container() {
    "$engine_command" start "$1" >/dev/null
}

engine_container_metadata() {
    local format metadata id runtime_name managed profile
    printf -v format '{{.Id}} %s {{index .Config.Labels "%s"}} {{if eq (index .Config.Labels "dev.baibysitter.profile") "offline-worker"}}offline-worker{{else}}developer{{end}}' "$engine_runtime_format" "$2"
    metadata=$("$engine_command" inspect --type container --format "$format" "$1") || return
    read -r id runtime_name managed profile <<<"$metadata"
    [[ $id =~ ^[0-9a-f]{64}$ ]] || return 1
    printf '%s %s %s %s\n' "$id" "$runtime_name" "$managed" "$profile"
}

engine_list_containers() {
    "$engine_command" ps --all --filter "label=$1=true" --format '{{.Names}}'
}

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

engine_run_command() {
    local id=$1 user=$2 tty=$3
    shift 3
    local options=(--interactive)
    if [[ -n $user ]]; then options+=(--user "$user"); fi
    if [[ $tty == true ]]; then options+=(--tty); fi
    exec "$engine_command" exec "${options[@]}" "$id" "$@"
}

engine_container_logs() {
    "$engine_command" logs --tail 40 "$1"
}

engine_remove_container() {
    "$engine_command" rm --force "$1" >/dev/null
}
