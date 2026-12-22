#!/usr/bin/env bash

# Args: checkout root, operation (ids, names, resolve, default), optional image
# name for resolve. Validate the whole catalog before returning any results.
image_catalog() (
    local dir=$1/images operation=$2 requested=${3-} entry id alias path
    local LC_ALL=C id_pattern='[a-z0-9][a-z0-9._-]*'
    local alias_pattern="^$id_pattern(:$id_pattern)?$"
    local -a ids=() names=() lines=()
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
        # Phase 1 keeps the builtin recipe as an optional internal variant.
        path=$entry/Dockerfile.builtin
        if [[ -e $path || -L $path ]]; then
            [[ -f $path && -s $path && ! -L $path ]] || catalog_error "invalid builtin recipe for workspace image: $id"
        fi
        ids+=("$id")
        names+=("$id")
        canonical[$id]=$id
    done
    (( ${#ids[@]} )) || catalog_error 'workspace image catalog is empty'

    for id in "${ids[@]}"; do
        path=$dir/$id/aliases
        [[ -e $path || -L $path ]] || continue
        [[ -f $path && ! -L $path ]] || catalog_error "invalid aliases file for workspace image: $id"
        mapfile -t lines <"$path" || exit 1
        for alias in "${lines[@]}"; do
            [[ -n $alias ]] || continue
            [[ $alias =~ $alias_pattern ]] ||
                catalog_error "invalid workspace image alias: $alias"
            [[ ! ${canonical[$alias]+set} ]] || catalog_error "duplicate workspace image name: $alias"
            canonical[$alias]=$id
            names+=("$alias")
        done
    done

    case "$operation" in
        ids) printf '%s\n' "${ids[@]}" ;;
        names) printf '%s\n' "${names[@]}" ;;
        resolve)
            if [[ ! $requested =~ $alias_pattern || ! ${canonical[$requested]+set} ]]; then
                printf 'b9r: unknown workspace image %q; see b9r create --images.\n' "$requested" >&2
                exit 2
            fi
            printf '%s\n' "${canonical[$requested]}" ;;
        default)
            path=$dir/default
            [[ -f $path && ! -L $path ]] || catalog_error 'missing or invalid workspace image default'
            mapfile -t lines <"$path" || exit 1
            id=${lines[0]-}
            [[ ${#lines[@]} == 1 && $id =~ ^$id_pattern$ && ${canonical[$id]-} == "$id" ]] ||
                catalog_error 'workspace image default must name one canonical image ID'
            printf '%s\n' "$id" ;;
        *) catalog_error "invalid catalog operation: $operation" ;;
    esac
)
