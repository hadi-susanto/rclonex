#!/usr/bin/env bash
#
# Console prompts with `read`: ask_text, ask_valid_text, ask_confirm, and
# ask_choice. Prompt text and echo go to stderr; answers come back only
# through namerefs.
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
        if ! IFS= read -r -e -p "$prompt $hint " ask_answer; then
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
# When the result variable already holds one of the items, that item is
# marked "(current)" and an empty answer keeps it.
#
# Parameters:
#   prompt         Question shown above the list.
#   result_name    Name of the variable that receives the chosen item; its
#                  current value preselects a matching item.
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
    local ask_current=0
    local ask_hint="Choose [1-${#ask_items[@]}]: "
    local ask_mark

    __prompt_require_tty "$prompt" || return $?

    printf '%s\n' "$prompt" >&2

    for ask_index in "${!ask_items[@]}"; do
        ask_mark=""

        if (( ! ask_current )) && [[ "${ask_items[$ask_index]}" == "${ask_result_ref-}" ]]; then
            ask_current=$(( ask_index + 1 ))
            ask_mark=" (current)"
        fi

        printf '  %d) %s%s\n' "$(( ask_index + 1 ))" "${ask_items[$ask_index]}" "$ask_mark" >&2
    done

    if (( ask_current )); then
        ask_hint="Choose [1-${#ask_items[@]}, Enter = $ask_current]: "
    fi

    while true; do
        if ! IFS= read -r -e -p "$ask_hint" ask_answer; then
            printf '\n' >&2

            return 1
        fi

        if [[ -z "$ask_answer" ]] && (( ask_current )); then
            return 0
        fi

        if [[ "$ask_answer" =~ ^[0-9]+$ ]] && (( 10#$ask_answer >= 1 && 10#$ask_answer <= ${#ask_items[@]} )); then
            ask_result_ref="${ask_items[$(( 10#$ask_answer - 1 ))]}"

            return 0
        fi

        printf 'Please enter a number from 1 to %d.\n' "${#ask_items[@]}" >&2
    done
}

##
# ask_valid_text <prompt> <initial> <result_name> <validator> [arg...]
#
# Asks with ask_text until the validator accepts the answer. The validator is
# a function called as `validator arg... answer` (empty answers included, so
# it decides whether empty is allowed); it logs why it rejects one. Every
# attempt starts from the initial text again.
#
# Parameters:
#   prompt         Question shown to the user.
#   initial        Initial text of the answer (may be empty).
#   result_name    Name of the variable that receives the accepted answer.
#   validator      Function name: returns 0 to accept an answer.
#   arg            Arguments passed to the validator before the answer.
#
# Returns:
#   1 when the user cancels (Ctrl-D); the result is left unchanged.
#   2 when stdin is not a terminal.
#
# shellcheck disable=SC2034 # valid_result_ref writes to the caller's variable
ask_valid_text() {
    local prompt="$1"
    local initial="$2"
    local result_name="$3"
    local validator="$4"
    shift 4

    local -n valid_result_ref="$result_name"
    local valid_answer

    while true; do
        valid_answer=""
        ask_text "$prompt" "$initial" valid_answer || return $?

        if "$validator" "$@" "$valid_answer"; then
            valid_result_ref="$valid_answer"

            return 0
        fi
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
