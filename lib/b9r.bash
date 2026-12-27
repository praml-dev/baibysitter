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
    local cli=b9r current=$2 candidates candidate module words=() index colon_prefix= line=
    local colon_forward_re='^[[:blank:]]+forward[[:blank:]]+([0-9]{1,5}:)([a-zA-Z0-9_.-]*)$'
    COMPREPLY=()
    # Tab may query the PATH installation, not an arbitrary checkout. Allow
    # a path-qualified invocation only if it resolves to the same executable.
    if [[ $1 == */b9r ]]; then
        cli=$(type -P b9r) || return 0
        [[ $1 -ef $cli ]] || return 0
    fi
    if (( COMP_CWORD == 1 )); then
        candidates=$(command "$cli" --commands </dev/null 2>/dev/null) || return 0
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
    # Providers need the logical argument; Readline replaces only the
    # fragment after an unquoted colon.
    if [[ $module == forward && ${COMP_WORDS[3]-} == : ]]; then
        line=${COMP_LINE:0:COMP_POINT}
        line=${line#"${line%%[![:blank:]]*}"}
        line=${line#"${COMP_WORDS[0]}"}
        if [[ $line =~ $colon_forward_re ]]; then
            colon_prefix=${BASH_REMATCH[1]}
            current=$colon_prefix${BASH_REMATCH[2]}
            index=1
            words=("$current")
        fi
    fi
    # Bash keeps literal quotes in COMP_WORDS. Unwrap a complete image
    # argument for catalog lookup without evaluating shell syntax.
    if [[ $module == create ]] && (( index == 2 )); then
        case "${words[0]-}" in
            \"*\"|\'*\') words[0]=${words[0]:1:-1} ;;
        esac
    fi
    # Create arguments are image IDs or names, not paths. Preserve normal
    # Bash fallback elsewhere (for example after `b9r run --`).
    if [[ $module == create ]]; then
        compopt +o default 2>/dev/null || :
    else
        compopt -o default 2>/dev/null || :
    fi
    candidates=$(command "$cli" "$module" --complete "$index" "${words[@]}" </dev/null 2>/dev/null) || return 0
    while IFS= read -r candidate; do
        if [[ -n $candidate && $candidate == "$current"* ]]; then
            COMPREPLY+=("${candidate#"$colon_prefix"}")
        fi
    done <<<"$candidates"
    # The target port belongs to the same argument as the workspace name.
    if [[ $module == forward ]] && (( ${#COMPREPLY[@]} )); then
        compopt -o nospace 2>/dev/null || :
    fi
}

if [[ $- == *i* ]]; then
    complete -F _b9r_complete b9r
fi
