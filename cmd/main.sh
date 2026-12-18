#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=lib/log.sh
source "$RCLONEX_LIB/log.sh"

# Stores the command in options[CMD] (default: help) and every argument after
# it, unchanged, in args. Only -h/--help may appear before the command.
# shellcheck disable=SC2034,SC2178 # namerefs write to the caller's arrays
__parse_args() {
    local options_name="$1"
    local args_name="$2"
    shift 2

    local -n options_ref="$options_name"
    local -n args_ref="$args_name"

    options_ref=(
        [CMD]=""
    )
    args_ref=()

    if (( $# == 0 )); then
        options_ref[CMD]="help"

        return 0
    fi

    case "$1" in
        -h | --help)
            options_ref[CMD]="help"
            ;;

        -*)
            log_error "Unknown option: $1 (see 'rclonex help')"

            return 2
            ;;

        *)
            options_ref[CMD]="$1"
            ;;
    esac

    shift
    args_ref=("$@")
}

main() {
    local -A options=()
    local -a args=()

    __parse_args options args "$@" || return $?

    if [[ "${options[CMD]}" != "help" && "${options[CMD]}" != "__complete" && "${args[0]:-}" == "help" ]]; then
        exec bash "$RCLONEX_CMD/help.sh" "${options[CMD]}"
    fi

    case "${options[CMD]}" in
        help)
            exec bash "$RCLONEX_CMD/help.sh" "${args[@]}"
            ;;

        list | add | remove | edit | sync | mount | unmount | service | schedule | check | log)
            exec bash "$RCLONEX_CMD/${options[CMD]}.sh" "${args[@]}"
            ;;

        __complete)
            # Hidden: Tab completion for the shims in completion/ (D92).
            exec bash "$RCLONEX_CMD/complete.sh" "${args[@]}"
            ;;

        *)
            log_error "Unknown command: ${options[CMD]} (see 'rclonex help')"

            return 2
            ;;
    esac
}

main "$@"
