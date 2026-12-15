#!/usr/bin/env bash

engine_command=docker
engine_runtime_format='{{if eq (index .Config.Labels "dev.baibysitter.profile") "offline-worker"}}{{.HostConfig.Runtime}}{{else if eq (index .Config.Labels "dev.baibysitter.runtime") "builtin"}}builtin{{else}}{{.HostConfig.Runtime}}{{end}}'
source "$(dirname -- "${BASH_SOURCE[0]}")/oci.sh"

engine_has_runtime() {
    local runtimes
    # Older Docker clients can report a connection error and still exit zero
    # when a format is provided. A server version confirms a daemon response.
    runtimes=$(engine_info --format '{{if .ServerVersion}}{{println "server"}}{{range $name, $value := .Runtimes}}{{println $name}}{{end}}{{end}}') ||
        return
    case "$runtimes" in
        server) return 1 ;;
        server$'\n'*) grep -Fxq -- "$1" <<<"${runtimes#*$'\n'}" ;;
        *) engine_info_error ;;
    esac
}

engine_require_runtime() {
    local status
    if engine_has_runtime "$1"; then return 0; else status=$?; fi
    if (( status == 1 )); then
        printf 'b9r: Docker does not advertise %s. Configure the runtime on the execution host.\n' "$1" >&2
    fi
    return "$status"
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

# The worker path is intentionally separate from default workspace creation.
engine_worker_invoke() (
    local bounded=$1 config
    shift
    config=$(mktemp -d -- /tmp/b9r-docker.XXXXXXXX) || exit 1
    trap 'rm -rf -- "$config"' EXIT
    local -a deadline=()
    if [[ $bounded == true ]]; then deadline=(timeout --kill-after=2s 20s); fi
    "${deadline[@]}" env -i PATH="$PATH" HOME="$config" docker \
        --config "$config" --host unix:///var/run/docker.sock "$@"
)
engine_worker_docker() { engine_worker_invoke true "$@"; }

engine_worker_metadata() {
    local engine_command=engine_worker_docker
    engine_container_metadata "$@"
}

engine_worker_check_host() {
    local limits
    limits=$(engine_worker_docker info --format '{{.MemoryLimit}}/{{.SwapLimit}}/{{.CPUCfsQuota}}/{{.PidsLimit}}') || return
    if [[ $limits != true/true/true/true ]]; then
        printf 'b9r: Docker cannot enforce the offline worker resource limits.\n' >&2
        return 1
    fi
}

engine_worker_check_image() {
    local details
    details=$(engine_worker_docker image inspect --format '{{.Id}} {{if (index .Config "Volumes")}}volumes{{else}}plain{{end}}' "$1") ||
        return
    if [[ $details != "$1 plain" ]]; then
        printf 'b9r: offline workers require the exact local image without declared volumes.\n' >&2
        return 1
    fi
}

engine_worker_create() {
    local name=$1 image=$2 stage=$3 uid=$4 gid=$5 attempt=$6
    engine_worker_docker create --pull never --name "$name" --runtime runsc \
        --label dev.baibysitter.managed=true --label dev.baibysitter.profile=offline-worker \
        --label "dev.baibysitter.attempt=$attempt" \
        --network none --read-only --cap-drop ALL --security-opt no-new-privileges \
        --user "$uid:$gid" --pids-limit 64 --memory 256m --memory-swap 256m --cpus 1 --log-driver none \
        --tmpfs /work:rw,nosuid,nodev,size=16m,mode=1777 --workdir /work --env HOME=/work \
        --mount "type=bind,src=$stage/input,dst=/input,readonly,bind-recursive=disabled" \
        --mount "type=bind,src=$stage/skills,dst=/skills,readonly,bind-recursive=disabled" \
        --no-healthcheck --entrypoint /bin/sleep "$image" infinity
}

engine_worker_start() {
    local id=$1 uid=$2 gid=$3 stage=$4 limits mounts
    limits=$(engine_worker_docker inspect --type container --format '{{with .HostConfig}}{{.Runtime}}/{{.NetworkMode}}/{{.ReadonlyRootfs}}/{{.Privileged}}/{{.PidsLimit}}/{{.Memory}}/{{.MemorySwap}}/{{.NanoCpus}}/{{index .Tmpfs "/work"}}{{end}}' "$id") || return
    mounts=$(engine_worker_docker inspect --type container --format '{{range .Mounts}}{{println .Destination .Type .Source .RW}}{{end}}' "$id" |
        awk 'NF' | LC_ALL=C sort) || return
    if [[ $limits != runsc/none/true/false/64/268435456/268435456/1000000000/rw,nosuid,nodev,size=16m,mode=1777 ||
        $mounts != "/input bind $stage/input false"$'\n'"/skills bind $stage/skills false" ]]; then
        printf 'b9r: Docker did not apply the offline worker profile.\n' >&2
        return 1
    fi
    engine_worker_docker start "$id" >/dev/null &&
        engine_worker_docker exec "$id" /bin/sh -eu -c '
            uid=$(id -u); gid=$(id -g)
            test "$uid:$gid" = "$1" && test -w /work && test -r /input && test -r /skills
        ' sh "$uid:$gid"
}

engine_worker_run() {
    local id=$1
    shift
    engine_worker_invoke false exec --interactive "$id" "$@"
}

engine_worker_instances() {
    engine_worker_docker container ls -aq --no-trunc --filter label=dev.baibysitter.managed=true \
        --filter "label=dev.baibysitter.attempt=$1"
}

engine_worker_remove() {
    local remaining
    engine_worker_docker rm --force "$1" >/dev/null || return
    remaining=$(engine_worker_docker container ls -aq --no-trunc --filter "id=$1") || return
    if [[ -n $remaining ]]; then
        printf 'b9r: removal of offline worker %s could not be confirmed.\n' "$1" >&2
        return 1
    fi
}
