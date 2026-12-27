# Shared Bash and Zsh active-workspace integration.
b9r() {
    local rc=0
    if [[ ${1-} == use ]]; then
        B9R_SHELL_USE=1 command b9r "$@" || rc=$?
    else
        command b9r "$@" || rc=$?
    fi
    (( rc == 0 )) || return "$rc"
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
