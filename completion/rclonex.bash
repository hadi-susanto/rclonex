# shellcheck shell=bash
# Bash completion for rclonex.
#
# install.sh links this file where bash-completion loads it on the first Tab:
#   ~/.local/share/bash-completion/completions/rclonex
# Without the bash-completion package, source it from ~/.bashrc instead:
#   source /path/to/rclonex/completion/rclonex.bash
#
# Candidates come from the hidden 'rclonex __complete' command (D92), so
# pairs, options, and values always match the installed version. This file
# only passes it the words and hands the result to bash (D99).

_rclonex() {
    local cur=""
    local -a words=()
    local cword=0
    local output
    local line
    local breaks=""
    local prefix

    # bash-completion keeps KEY=VALUE and remote: as one word; plain
    # COMP_WORDS splits them at COMP_WORDBREAKS.
    if declare -F _get_comp_words_by_ref > /dev/null; then
        _get_comp_words_by_ref -n =: cur words cword
    else
        words=("${COMP_WORDS[@]}")
        cword="$COMP_CWORD"
        cur="${COMP_WORDS[COMP_CWORD]}"
    fi

    COMPREPLY=()

    # Always the rclonex on PATH, never the typed word: Tab on ./rclonex in
    # an untrusted directory must not run that directory's file.
    output="$(command rclonex __complete "${words[@]:1:cword}" 2>/dev/null)" || return 0

    case "$output" in
        @dirs)
            if declare -F _filedir > /dev/null; then
                _filedir -d
            else
                compopt -o filenames 2>/dev/null
                mapfile -t COMPREPLY < <(compgen -d -- "$cur")
            fi

            return 0
            ;;

        @files)
            if declare -F _filedir > /dev/null; then
                _filedir
            else
                compopt -o filenames 2>/dev/null
                mapfile -t COMPREPLY < <(compgen -f -- "$cur")
            fi

            return 0
            ;;
    esac

    while IFS= read -r line; do
        if [[ -n "$line" && "$line" == "$cur"* ]]; then
            COMPREPLY+=("$line")
        fi
    done <<< "$output"

    if (( ${#COMPREPLY[@]} == 1 )) && [[ "${COMPREPLY[0]}" == *[=:] ]]; then
        compopt -o nospace 2>/dev/null
    fi

    # Readline replaces only the text after the last word break, so drop
    # what comes before it from each match.
    if [[ "${COMP_WORDBREAKS-}" == *=* ]]; then
        breaks+="="
    fi

    if [[ "${COMP_WORDBREAKS-}" == *:* ]]; then
        breaks+=":"
    fi

    if [[ -n "$breaks" && "$cur" == *["$breaks"]* ]]; then
        prefix="${cur%"${cur##*["$breaks"]}"}"
        COMPREPLY=("${COMPREPLY[@]#"$prefix"}")
    fi

    return 0
}

complete -F _rclonex rclonex
