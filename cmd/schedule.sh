#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=lib/log.sh
source "$RCLONEX_LIB/log.sh"

readonly __SCHEDULE_ACTIONS="enable, disable, status, or restart"

# Picks the action: the first argument before "--" that is not an option.
# Every other argument, "--" included, is passed on in order. A second action
# word is an error, so a pair named like an action goes after "--".
# shellcheck disable=SC2034,SC2153 # namerefs write to the caller's arrays
__parse_args() {
    local options_name="$1"
    local args_name="$2"
    shift 2

    local -n options_ref="$options_name"
    local -n args_ref="$args_name"

    options_ref=(
        [CMD]=""
        [HELP]=0
    )
    args_ref=()

    while (( $# > 0 )); do
        case "$1" in
            enable | disable | status | restart | ready | notify)
                if [[ -n "${options_ref[CMD]}" ]]; then
                    log_error "Only one action is allowed: ${options_ref[CMD]} or $1"

                    return 2
                fi

                options_ref[CMD]="$1"
                shift
                ;;

            -h | --help)
                options_ref[HELP]=1
                shift
                ;;

            --)
                args_ref+=("$@")
                break
                ;;

            -*)
                args_ref+=("$1")
                shift
                ;;

            *)
                if [[ -z "${options_ref[CMD]}" ]]; then
                    log_error "Unknown action: $1 ($__SCHEDULE_ACTIONS)"

                    return 2
                fi

                args_ref+=("$1")
                shift
                ;;
        esac
    done
}

# shellcheck disable=SC2034 # args is filled and read through namerefs
main() {
    local -A options=()
    local -a args=()

    __parse_args options args "$@" || return $?

    if (( options[HELP] )); then
        exec bash "$RCLONEX_CMD/help.sh" schedule
    fi

    case "${options[CMD]}" in
        enable | disable | status | restart | ready | notify)
            exec bash "$RCLONEX_CMD/schedule/${options[CMD]}.sh" "${args[@]}"
            ;;

        *)
            log_error "Specify an action: $__SCHEDULE_ACTIONS (see 'rclonex schedule --help')"

            return 2
            ;;
    esac
}

main "$@"
