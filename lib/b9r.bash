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
    local current=$2 candidates candidate
    COMPREPLY=()
    if (( COMP_CWORD != 1 )); then
        compopt -o default
        return
    fi
    candidates=$(command b9r --commands </dev/null 2>/dev/null) || return 0
    while IFS= read -r candidate; do
        if [[ $candidate == "$current"* ]]; then
            COMPREPLY+=("$candidate")
        fi
    done <<<"$candidates"
}

if [[ $- == *i* ]]; then
    complete -F _b9r_complete b9r
fi
