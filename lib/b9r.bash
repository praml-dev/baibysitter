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
    local cli=b9r current=$2 candidates candidate module words=() index colon_prefix= completed_image line=
    local colon_image_re='^[[:blank:]]+create[[:blank:]]+([a-z0-9][a-z0-9._-]*:)([a-z0-9._-]*)([[:blank:]]|$)'
    local colon_forward_re='^[[:blank:]]+forward[[:blank:]]+([0-9]{1,5}:)([a-zA-Z0-9_.-]*)$'
    # For ./b9r (or another explicit path), query that checkout.
    if [[ $1 == */b9r ]]; then cli=$1; fi
    COMPREPLY=()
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
    if [[ ( $module == create || $module == forward ) && ${COMP_WORDS[3]-} == : ]]; then
        line=${COMP_LINE:0:COMP_POINT}
        line=${line#"${line%%[![:blank:]]*}"}
        line=${line#"${COMP_WORDS[0]}"}
    fi
    if [[ $line =~ $colon_image_re ]]; then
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
    elif [[ $line =~ $colon_forward_re ]]; then
        colon_prefix=${BASH_REMATCH[1]}
        current=$colon_prefix${BASH_REMATCH[2]}
        index=1
        words=("$current")
    fi
    # Bash keeps literal quotes in COMP_WORDS. Unwrap a complete image
    # argument for catalog lookup without evaluating shell syntax.
    if [[ $module == create ]] && (( index == 2 )); then
        case "${words[0]-}" in
            \"*\"|\'*\') words[0]=${words[0]:1:-1} ;;
        esac
    fi
    # An image or naming keyword never falls back to a filename. Preserve
    # normal Bash fallback elsewhere (for example after `b9r run --`).
    if [[ $module == create ]] && (( index <= 2 )); then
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
