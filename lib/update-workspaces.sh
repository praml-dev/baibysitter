#!/usr/bin/env bash
# Called by b9r update from the newly fetched checkout.
set -euo pipefail

if [[ ! -t 0 ]] || ! { exec {prompt_fd}<>/dev/tty; } 2>/dev/null; then
    printf 'b9r: skipping workspace recreation without an interactive terminal.\n' >&2
    exit 0
fi
source "${BASH_SOURCE[0]%/*}/workspace.sh"
workspace_backend
names=$(engine_list_containers "$workspace_label")
[[ -n $names ]] || exit 0
printf 'Workspace update on %s (%s). Rebuilding replaces the workspace, starts it fresh,\nand deletes its local data; forwarding connections will be interrupted.\n' "$B9R_ENGINE" "$B9R_RUNTIME" >&"$prompt_fd"
status=0
while IFS= read -r name; do
    if ! id=$(workspace_container_id "$name") || ! image_id=$(engine_workspace_image_id "$id"); then
        status=1
        continue
    fi
    if [[ -z $image_id ]]; then
        # Setup/diagnostic probes are managed containers too, but are never recreated.
        if ! shell_user=$(engine_workspace_shell_user "$id"); then
            status=1
            continue
        fi
        if [[ -z $shell_user ]]; then
            printf 'b9r: skipping temporary workspace %s (no recorded image).\n' "$name" >&2
            continue
        fi
        printf 'b9r: workspace %s has no recorded image; recreate it with b9r create before updating.\n' \
            "$name" >&2
        status=1
        continue
    fi
    printf 'Delete and recreate %s from %q? (y/N) ' "$name" "$image_id" >&"$prompt_fd"
    IFS= read -r -u "$prompt_fd" answer || break
    [[ $answer == [yY] ]] || continue
    if ! image_id=$(image_catalog "$workspace_root" resolve "$image_id"); then
        status=1
        continue
    fi
    if ! workspace_create "$name" "$image_id" '' "$id" {prompt_fd}>&- </dev/null; then
        printf 'b9r: could not recreate %s. If it was removed, retry with b9r create %s as %s.\n' \
            "$name" "$image_id" "$name" >&2
        status=1
    fi
done <<<"$names"
exit "$status"
