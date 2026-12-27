#!/usr/bin/env bash

# Args: checkout root, operation (ids, resolve, default, lint), optional image ID.
# Lookup validates the selected recipe; lint checks the entire catalog in CI.
image_catalog() (
    local dir=$1/images operation=$2 requested=${3-} entry id
    local LC_ALL=C id_pattern='[a-z0-9][a-z0-9._-]*'
    local -a ids=() lines=()
    shopt -s nullglob

    catalog_error() { printf 'b9r: %s\n' "$*" >&2; exit 1; }

    valid_recipe() {
        [[ $1 =~ ^$id_pattern$ && ! -L $dir/$1 &&
            -f $dir/$1/Dockerfile && -s $dir/$1/Dockerfile && ! -L $dir/$1/Dockerfile ]]
    }

    catalog_default() {
        [[ -f $dir/default && ! -L $dir/default ]] || catalog_error 'missing or invalid workspace image default'
        mapfile -t lines <"$dir/default" || exit 1
        [[ ${#lines[@]} == 1 ]] && valid_recipe "${lines[0]}" ||
            catalog_error 'workspace image default must name one canonical image ID'
        printf '%s\n' "${lines[0]}"
    }

    [[ -d $dir && ! -L $dir ]] || catalog_error 'missing or linked workspace image directory'
    case "$operation" in
        resolve)
            if [[ ! $requested =~ ^$id_pattern$ ||
                ( ! -e $dir/$requested/Dockerfile && ! -L $dir/$requested/Dockerfile ) ]]; then
                printf 'b9r: unknown workspace image %q; see b9r create --images.\n' "$requested" >&2
                exit 2
            fi
            valid_recipe "$requested" || catalog_error "invalid workspace image entry: $requested"
            printf '%s\n' "$requested" ;;
        default) catalog_default ;;
        ids|lint)
            for entry in "$dir"/*; do
                [[ -e $entry/Dockerfile || -L $entry/Dockerfile ]] || continue
                id=${entry##*/}
                if valid_recipe "$id"; then
                    ids+=("$id")
                elif [[ $operation == lint ]]; then
                    catalog_error "invalid workspace image entry: $id"
                fi
            done
            if [[ $operation == lint ]]; then
                catalog_default >/dev/null
            else
                (( ${#ids[@]} )) || catalog_error 'workspace image catalog is empty'
                printf '%s\n' "${ids[@]}"
            fi ;;
        *) catalog_error "invalid catalog operation: $operation" ;;
    esac
)
