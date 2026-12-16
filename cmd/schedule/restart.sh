#!/usr/bin/env bash
set -euo pipefail

# rclonex schedule restart <pair>: rebuilds the schedule's units from the
# pair file and restarts the timer; a running sync is not stopped (D76).
# Started by cmd/schedule.sh.

# shellcheck source=lib/log.sh
source "$RCLONEX_LIB/log.sh"
# shellcheck source=lib/pairs.sh
source "$RCLONEX_LIB/pairs.sh"
# shellcheck source=lib/systemd.sh
source "$RCLONEX_LIB/systemd.sh"
# shellcheck source=lib/schedule.sh
source "$RCLONEX_LIB/schedule.sh"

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
    local -A config=()
    local pair

    if (( ${#args_ref[@]} != 1 )); then
        log_error "schedule restart takes one pair${args_ref[*]:+: ${args_ref[*]}}"

        return 2
    fi

    pair="${args_ref[0]}"
    pair_require_kind "$pair" sync config "run on a schedule" || return $?

    if [[ -z "${config[SCHEDULE]}" ]]; then
        log_error "[$pair] has no SCHEDULE; set it with 'rclonex edit $pair'"

        return 2
    fi

    schedule_valid "${config[SCHEDULE]}" || return 2
}

__restart() {
    local pair="$1"
    local -A config=()
    local -a runs=()
    local service
    local timer
    local calendar=""

    pair_load "$pair" config || return 1
    service="$(unit_path "$pair")"
    timer="$(unit_path "$pair" timer)"

    if [[ -L "$timer" || ! -f "$timer" ]] || ! unit_is_managed "$timer" \
        || [[ "$(unit_kind "$service")" != "schedule" ]]; then
        log_error "[$pair] has no schedule; run 'rclonex schedule enable $pair'"

        return 1
    fi

    schedule_to_calendar "${config[SCHEDULE]}" calendar || return 1
    unit_write_schedule "$pair" "$RCLONEX_ROOT/rclonex" "$calendar" \
        "${config[SCHEDULE_AC_POWER]}" "${config[SCHEDULE_RANDOM_DELAY]}" || return 1

    if ! unit_restart "$pair" timer; then
        log_error "[$pair] systemctl --user restart $(unit_name "$pair" timer) failed"
        unit_journal_hint "$pair"

        return 1
    fi

    schedule_next_runs "$calendar" 1 runs
    log_success "[$pair] schedule restarted: next run ${runs[0]:-as scheduled (${config[SCHEDULE]})}"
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
    unit_require_manager || return $?
    __restart "${args[0]}"
}

main "$@"
