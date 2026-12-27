#!/usr/bin/env bash

# Args: checkout root, operation (ids, resolve, default), optional image ID
# for resolve. Validate the whole catalog before returning any results.
image_catalog() (
    local dir=$1/images operation=$2 requested=${3-} entry id path
    local LC_ALL=C id_pattern='[a-z0-9][a-z0-9._-]*'
    local -a ids=() lines=()
    local -A canonical=()
    shopt -s nullglob

    catalog_error() {
        printf 'b9r: %s\n' "$*" >&2
        exit 1
    }

    [[ -d $dir && ! -L $dir ]] || catalog_error 'missing or linked workspace image directory'
    for entry in "$dir"/*; do
        # A directory without a canonical recipe is not a catalog entry.
        path=$entry/Dockerfile
        [[ -e $path || -L $path ]] || continue
        id=${entry##*/}
        [[ $id =~ ^$id_pattern$ && ! -L $entry && -f $path && -s $path && ! -L $path ]] ||
            catalog_error "invalid workspace image entry: $id"
        ids+=("$id")
        canonical[$id]=1
    done
    (( ${#ids[@]} )) || catalog_error 'workspace image catalog is empty'

    case "$operation" in
        ids) printf '%s\n' "${ids[@]}" ;;
        resolve)
            if [[ ! $requested =~ ^$id_pattern$ || ! ${canonical[$requested]+set} ]]; then
                printf 'b9r: unknown workspace image %q; see b9r create --images.\n' "$requested" >&2
                exit 2
            fi
            printf '%s\n' "$requested" ;;
        default)
            path=$dir/default
            [[ -f $path && ! -L $path ]] || catalog_error 'missing or invalid workspace image default'
            mapfile -t lines <"$path" || exit 1
            id=${lines[0]-}
            [[ ${#lines[@]} == 1 && $id =~ ^$id_pattern$ && ${canonical[$id]+set} ]] ||
                catalog_error 'workspace image default must name one canonical image ID'
            printf '%s\n' "$id" ;;
        *) catalog_error "invalid catalog operation: $operation" ;;
    esac
)
