# Source in Bash to let b9r change the calling shell's active workspace.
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
