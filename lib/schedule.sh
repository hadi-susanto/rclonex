#!/usr/bin/env bash

if [[ -n "${__RCLONEX_SCHEDULE_LOADED:-}" ]]; then
    return 0
fi

readonly __RCLONEX_SCHEDULE_LOADED=1

# shellcheck source=lib/log.sh
source "$RCLONEX_LIB/log.sh"

# Interval shorthands that divide an hour or a day evenly (D71).
readonly __SCHEDULE_MINUTES=" 1 2 3 4 5 6 10 12 15 20 30 "
readonly __SCHEDULE_HOURS=" 1 2 3 4 6 8 12 "

##
# schedule_to_calendar <spec> <result_name> [error_name]
#
# Turns a SCHEDULE value into the OnCalendar= expression of its timer. An
# interval shorthand maps to a fixed expression: <n>m (n divides 60) to
# "*-*-* *:00/<n>:00", <n>h (n divides 24) to "*-*-* 00/<n>:00:00", and 1d
# to "*-*-* 00:00:00". Anything else must pass `systemd-analyze calendar`,
# whose normalized form is the result (the spec itself when it prints none).
#
# Parameters:
#   spec           SCHEDULE value.
#   result_name    Name of the variable that receives the expression.
#   error_name     Optional variable that receives why the spec is invalid.
#
# Returns:
#   1 when the spec is invalid or systemd-analyze is missing (not logged).
#
# shellcheck disable=SC2034 # calendar_ref and calendar_error_ref write to the caller's variables
schedule_to_calendar() {
    local spec="$1"
    local result_name="$2"
    local error_name="${3:-}"
    local calendar_dummy=""
    local output
    local line
    local count
    local unit

    if [[ -z "$error_name" ]]; then
        error_name="calendar_dummy"
    fi

    local -n calendar_ref="$result_name"
    local -n calendar_error_ref="$error_name"

    calendar_error_ref=""

    if [[ -z "$spec" || "$spec" == *[[:cntrl:]]* ]]; then
        calendar_error_ref="must be an interval (15m, 1h, 1d) or a calendar expression"

        return 1
    fi

    if [[ "$spec" =~ ^([1-9][0-9]*)([mhd])$ ]]; then
        count="${BASH_REMATCH[1]}"
        unit="${BASH_REMATCH[2]}"

        if [[ "$unit" == "m" && "$__SCHEDULE_MINUTES" == *" $count "* ]]; then
            calendar_ref="*-*-* *:00/$count:00"

            return 0
        fi

        if [[ "$unit" == "h" && "$__SCHEDULE_HOURS" == *" $count "* ]]; then
            calendar_ref="*-*-* 00/$count:00:00"

            return 0
        fi

        if [[ "$unit" == "d" && "$count" == "1" ]]; then
            calendar_ref="*-*-* 00:00:00"

            return 0
        fi

        calendar_error_ref="$spec does not divide an hour or a day evenly; use a calendar expression instead, for example '*:0/45' runs at :00 and :45"

        return 1
    fi

    if ! command -v systemd-analyze > /dev/null 2>&1; then
        calendar_error_ref="systemd-analyze not found; cannot check the calendar expression"

        return 1
    fi

    if ! output="$(systemd-analyze calendar -- "$spec" 2>/dev/null)"; then
        calendar_error_ref="'$spec' is not a valid interval (15m, 1h, 1d) or calendar expression (see 'systemd-analyze calendar')"

        return 1
    fi

    calendar_ref="$spec"

    while IFS= read -r line; do
        if [[ "$line" =~ ^[[:space:]]*Normalized\ form:\ (.+)$ ]]; then
            calendar_ref="${BASH_REMATCH[1]}"
        fi
    done <<< "$output"
}

##
# schedule_valid <spec>
#
# Validator for ask_valid_text and options: logs why a SCHEDULE value is
# invalid.
#
# Parameters:
#   spec    SCHEDULE value.
#
# Returns:
#   1 when the spec is invalid (logged).
#
schedule_valid() {
    local spec="$1"
    local calendar=""
    local error=""

    if schedule_to_calendar "$spec" calendar error; then
        return 0
    fi

    log_error "SCHEDULE $error"

    return 1
}

##
# schedule_shorthands <result_name>
#
# Lists every interval shorthand schedule_to_calendar maps without
# systemd-analyze: the minutes, then the hours, then 1d.
#
# Parameters:
#   result_name    Name of the indexed array that receives the shorthands.
#
# shellcheck disable=SC2034 # shorthands_ref writes to the caller's array
schedule_shorthands() {
    local result_name="$1"
    local -n shorthands_ref="$result_name"
    local count

    shorthands_ref=()

    for count in $__SCHEDULE_MINUTES; do
        shorthands_ref+=("${count}m")
    done

    for count in $__SCHEDULE_HOURS; do
        shorthands_ref+=("${count}h")
    done

    shorthands_ref+=("1d")
}

##
# schedule_next_runs <calendar> <count> <result_name>
#
# Lists the next runs of a calendar expression, as systemd-analyze prints
# them (for example "Wed 2026-12-16 10:15:00 WIB").
#
# Parameters:
#   calendar       OnCalendar= expression.
#   count          How many runs.
#   result_name    Name of the indexed array that receives the times; empty
#                  when systemd-analyze is missing or prints none.
#
# shellcheck disable=SC2034 # runs_ref writes to the caller's array
schedule_next_runs() {
    local calendar="$1"
    local count="$2"
    local result_name="$3"
    local -n runs_ref="$result_name"
    local output=""
    local line

    runs_ref=()

    if ! command -v systemd-analyze > /dev/null 2>&1; then
        return 0
    fi

    output="$(systemd-analyze calendar --iterations="$count" -- "$calendar" 2>/dev/null)" || return 0

    while IFS= read -r line; do
        if [[ "$line" =~ ^[[:space:]]*(Next\ elapse|Iteration\ \#[0-9]+):\ (.+)$ ]]; then
            runs_ref+=("${BASH_REMATCH[2]}")
        fi
    done <<< "$output"
}
