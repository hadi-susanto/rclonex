#!/usr/bin/env bash
set -euo pipefail

# rclonex schedule notify <unit>: the ExecStart= of rclonex-notify@.service,
# started by OnFailure= of a schedule service (%i is its name). Shows a
# desktop notification with notify-send when present, else logs a warning
# (the journal keeps it); always exits 0 so the notice never fails (D78).
# Started by cmd/schedule.sh.

# shellcheck source=lib/log.sh
source "$RCLONEX_LIB/log.sh"
# shellcheck source=lib/pairs.sh
source "$RCLONEX_LIB/pairs.sh"

# shellcheck disable=SC2034 # namerefs write to the caller's arrays
__parse_args() {
    local options_name="$1"
    local args_name="$2"
    shift 2

    local -n options_ref="$options_name"
    local -n args_ref="$args_name"

    options_ref=(
        [HELP]=0
    )
    args_ref=()

    while (( $# > 0 )); do
        case "$1" in
            -h | --help)
                options_ref[HELP]=1
                shift
                ;;

            --)
                shift
                args_ref+=("$@")
                break
                ;;

            -*)
                log_error "Unknown option: $1"

                return 2
                ;;

            *)
                args_ref+=("$1")
                shift
                ;;
        esac
    done
}

# shellcheck disable=SC2178 # args_ref is a nameref to the caller's array
__validate_options() {
    local args_name="$2"
    local -n args_ref="$args_name"

    if (( ${#args_ref[@]} != 1 )); then
        log_error "schedule notify takes one unit name${args_ref[*]:+: ${args_ref[*]}}"

        return 2
    fi
}

__notify() {
    local unit="$1"
    local pair="${unit#rclonex-}"
    local title
    local body

    pair="${pair%.service}"
    title="rclonex: sync of $pair failed"
    body="See: journalctl --user -u $unit"

    # D91: point to rclonex log when the unit is a pair's.
    if [[ "$unit" == "rclonex-$pair.service" ]] && pair_valid_id "$pair"; then
        body="See: rclonex log $pair --last"
    fi

    if command -v notify-send > /dev/null 2>&1 \
        && notify-send --app-name=rclonex "$title" "$body" > /dev/null 2>&1; then
        return 0
    fi

    log_warn "$title. $body"
}

# shellcheck disable=SC2034 # args is filled and read through namerefs
main() {
    local -A options=()
    local -a args=()

    __parse_args options args "$@" || return $?

    if (( options[HELP] )); then
        exec bash "$RCLONEX_CMD/help.sh" schedule
    fi

    __validate_options options args || return $?
    __notify "${args[0]}"
}

main "$@"
