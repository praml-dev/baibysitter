#!/usr/bin/env bash

engine_has_runtime() {
    local runtimes
    runtimes=$(docker info --format '{{range $name, $value := .Runtimes}}{{println $name}}{{end}}') ||
        return
    grep -Fxq -- "$1" <<<"$runtimes"
}

engine_build_image() {
    local image
    image=$(docker build --quiet - <"$1") || return
    if [[ ! $image =~ ^sha256:[0-9a-f]{64}$ ]]; then
        printf 'b9r: Docker did not return an image ID.\n' >&2
        return 1
    fi
    printf '%s\n' "$image"
}

engine_create_container() {
    docker create --name "$1" --runtime "$2" --label "$3=true" "$4"
}

engine_start_container() {
    docker start "$1" >/dev/null
}

engine_container_metadata() {
    local format metadata id runtime_name managed
    printf -v format '{{.Id}} {{.HostConfig.Runtime}} {{index .Config.Labels "%s"}}' "$2"
    metadata=$(docker inspect --type container --format "$format" "$1") || return
    read -r id runtime_name managed <<<"$metadata"
    [[ $id =~ ^[0-9a-f]{64}$ ]] || return 1
    printf '%s %s %s\n' "$id" "$runtime_name" "$managed"
}

engine_list_containers() {
    docker ps --all --filter "label=$1=true" --format '{{.Names}}'
}

engine_wait_for_command() {
    local seconds=$1 id=$2
    shift 2
    timeout "${seconds}s" bash -c '
        id=$1
        shift
        until docker exec "$id" "$@" >/dev/null 2>&1; do sleep 1; done
    ' b9r-wait "$id" "$@"
}

engine_run_command() {
    local id=$1 user=$2 tty=$3
    shift 3
    local options=(--interactive)
    if [[ -n $user ]]; then options+=(--user "$user"); fi
    if [[ $tty == true ]]; then options+=(--tty); fi
    exec docker exec "${options[@]}" "$id" "$@"
}

engine_container_logs() {
    docker logs --tail 40 "$1"
}

engine_remove_container() {
    docker rm --force "$1" >/dev/null
}
