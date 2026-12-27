# Source in Zsh for active workspace selection and native completion.
source "${${(%):-%x}:A:h}/b9r-shell.sh"

_b9r_zsh_complete() {
    emulate -L zsh
    local cli=b9r module output index
    local -a candidates args
    if [[ ${words[1]} == */b9r ]]; then
        cli=$(whence -p b9r) || return 1
        [[ ${words[1]} -ef $cli ]] || return 1
    fi
    if (( CURRENT == 2 )); then
        output=$(command "$cli" --commands </dev/null 2>/dev/null) || return 1
    elif (( CURRENT > 2 )); then
        module=${(Q)words[2]}
        index=$((CURRENT - 2))
        args=("${(@Q)words[3,CURRENT]}")
        output=$(command "$cli" "$module" --complete "$index" "${args[@]}" </dev/null 2>/dev/null) || output=
    else
        return 1
    fi
    candidates=("${(@f)output}")
    if [[ -n $output ]]; then
        if [[ $module == forward ]]; then
            compadd -S '' -- "${candidates[@]}" && return 0
        else
            compadd -- "${candidates[@]}" && return 0
        fi
    fi
    # Image IDs and names are not filenames. Other commands can complete paths.
    [[ $module == create || $CURRENT == 2 ]] && return 0
    _files
}

if [[ -o interactive ]]; then
    # Reuse an existing completion system (e.g. Oh My Zsh), or initialize
    # Zsh's native completion while excluding insecure completion directories.
    if (( ! $+functions[compdef] )); then
        autoload -Uz compinit
        compinit -i
    fi
    compdef _b9r_zsh_complete b9r
fi
