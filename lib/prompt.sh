#!/usr/bin/env bash
#
# Console prompts with `read`: ask_text, ask_confirm, and ask_choice. Prompt
# text and echo go to stderr; answers come back only through namerefs.
# Sourcing never fails and never reads input: a missing terminal is reported
# when a function is called, so commands can source this file and still run
# with -y.

if [[ -n "${__RCLONEX_PROMPT_LOADED:-}" ]]; then
    return 0
fi

readonly __RCLONEX_PROMPT_LOADED=1

# shellcheck source=lib/log.sh
source "$RCLONEX_LIB/log.sh"

##
# ask_text <prompt> <default> <result_name>
#
# Asks for a line of text with readline editing, pre-filled with default.
#
# Parameters:
#   prompt         Question shown to the user.
#   default        Initial text of the answer (may be empty).
#   result_name    Name of the variable that receives the answer.
#
# Returns:
#   1 when the user cancels (Ctrl-D); the result is left unchanged.
#   2 when stdin is not a terminal.
#
# shellcheck disable=SC2034 # ask_result_ref writes to the caller's variable
ask_text() {
    local prompt="$1"
    local default="$2"
    local result_name="$3"
    local -n ask_result_ref="$result_name"
    local ask_answer

    __prompt_require_tty "$prompt" || return $?

    if ! IFS= read -r -e -i "$default" -p "$prompt: " ask_answer; then
        printf '\n' >&2

        return 1
    fi

    ask_result_ref="$ask_answer"
}

##
# ask_confirm <prompt> [default]
#
# Asks a yes/no question and repeats it until the answer is valid. An empty
# answer takes the default.
#
# Parameters:
#   prompt     Question shown to the user.
#   default    1 for yes, 0 for no (the default).
#
# Returns:
#   1 for no or a cancel (Ctrl-D).
#   2 when stdin is not a terminal.
#
ask_confirm() {
    local prompt="$1"
    local default="${2:-0}"
    local hint="[y/N]"
    local ask_answer

    __prompt_require_tty "$prompt" || return $?

    if (( default )); then
        hint="[Y/n]"
    fi

    while true; do
        if ! IFS= read -r -p "$prompt $hint " ask_answer; then
            printf '\n' >&2

            return 1
        fi

        case "${ask_answer,,}" in
            "")
                if (( default )); then
                    return 0
                fi

                return 1
                ;;

            y | yes)
                return 0
                ;;

            n | no)
                return 1
                ;;

            *)
                printf 'Please answer y or n.\n' >&2
                ;;
        esac
    done
}

##
# ask_choice <prompt> <result_name> <item>...
#
# Shows a numbered list and asks for a number until the answer is valid.
#
# Parameters:
#   prompt         Question shown above the list.
#   result_name    Name of the variable that receives the chosen item.
#   item           Choices, in order.
#
# Returns:
#   1 when the user cancels (Ctrl-D); the result is left unchanged.
#   2 when stdin is not a terminal.
#
# shellcheck disable=SC2034 # ask_result_ref writes to the caller's variable
ask_choice() {
    local prompt="$1"
    local result_name="$2"
    shift 2

    local -n ask_result_ref="$result_name"
    local -a ask_items=("$@")
    local ask_answer
    local ask_index

    __prompt_require_tty "$prompt" || return $?

    printf '%s\n' "$prompt" >&2

    for ask_index in "${!ask_items[@]}"; do
        printf '  %d) %s\n' "$(( ask_index + 1 ))" "${ask_items[$ask_index]}" >&2
    done

    while true; do
        if ! IFS= read -r -p "Choose [1-${#ask_items[@]}]: " ask_answer; then
            printf '\n' >&2

            return 1
        fi

        if [[ "$ask_answer" =~ ^[0-9]+$ ]] && (( 10#$ask_answer >= 1 && 10#$ask_answer <= ${#ask_items[@]} )); then
            ask_result_ref="${ask_items[$(( 10#$ask_answer - 1 ))]}"

            return 0
        fi

        printf 'Please enter a number from 1 to %d.\n' "${#ask_items[@]}" >&2
    done
}

__prompt_require_tty() {
    local prompt="$1"

    if [[ -t 0 ]]; then
        return 0
    fi

    log_error "Cannot ask without a terminal: $prompt"

    return 2
}
