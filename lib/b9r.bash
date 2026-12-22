# Source in Bash for active workspace selection and interactive completion.
b9r() {
    local status=0
    if [[ ${1-} == use ]]; then
        B9R_SHELL_USE=1 command b9r "$@" || status=$?
    else
        command b9r "$@" || status=$?
    fi
    (( status == 0 )) || return "$status"
    case "${1-}:$#" in
        create:4) export B9R_CURRENT_NAME="$4" ;;
        use:2)
            case "$2" in
                help|--help|-h|--list) ;;
                *) export B9R_CURRENT_NAME="$2" ;;
            esac ;;
        use:3) export B9R_CURRENT_NAME="$3" ;;
        rm:1) unset B9R_CURRENT_NAME ;;
    esac
}

_b9r_complete() {
    local current=$2 candidates candidate module words=() index colon_prefix= completed_image
    local colon_image_re='^b9r[[:blank:]]+create[[:blank:]]+([a-z0-9][a-z0-9._-]*:)([a-z0-9._-]*)([[:blank:]]|$)'
    COMPREPLY=()
    if (( COMP_CWORD == 1 )); then
        candidates=$(command b9r --commands </dev/null 2>/dev/null) || return 0
        while IFS= read -r candidate; do
            if [[ $candidate == "$current"* ]]; then
                COMPREPLY+=("$candidate")
            fi
        done <<<"$candidates"
        return
    fi

    module=${COMP_WORDS[1]}
    index=$((COMP_CWORD - 1))
    words=("${COMP_WORDS[@]:2:COMP_CWORD-1}")
    # Readline splits an unquoted colon alias into separate words. Restore
    # create's IMAGE argument for the provider, but insert only the suffix
    # after the colon when completing IMAGE itself.
    if [[ $module == create && ${COMP_WORDS[3]-} == : &&
        ${COMP_LINE:0:COMP_POINT} =~ $colon_image_re ]]; then
        completed_image=${BASH_REMATCH[1]}${BASH_REMATCH[2]}
        if [[ -z ${BASH_REMATCH[3]} ]]; then
            colon_prefix=${BASH_REMATCH[1]}
            current=$completed_image
            index=1
            words=("$current")
        elif (( COMP_CWORD >= 5 )); then
            index=$((index - 2))
            words=("$completed_image" "${words[@]:3}")
        fi
    fi
    # Modules may return no candidates when normal Bash completion is preferable
    # (for example after `b9r run --`). Do not let a failed provider break Tab.
    compopt -o default 2>/dev/null || :
    candidates=$(command b9r "$module" --complete "$index" "${words[@]}" </dev/null 2>/dev/null) || return 0
    while IFS= read -r candidate; do
        if [[ -n $candidate && $candidate == "$current"* ]]; then
            COMPREPLY+=("${candidate#"$colon_prefix"}")
        fi
    done <<<"$candidates"
}

if [[ $- == *i* ]]; then
    complete -F _b9r_complete b9r
fi
