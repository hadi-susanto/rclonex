#!/usr/bin/env bash
set -euo pipefail

# rclonex schedule disable <pair>: stops and disables the timer, then
# deletes the schedule's units; a running sync finishes. The SCHEDULE keys
# stay in the pair file. Started by cmd/schedule.sh.

# shellcheck source=lib/log.sh
source "$RCLONEX_LIB/log.sh"
# shellcheck source=lib/pairs.sh
source "$RCLONEX_LIB/pairs.sh"
# shellcheck source=lib/systemd.sh
source "$RCLONEX_LIB/systemd.sh"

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
        log_error "schedule disable takes one pair${args_ref[*]:+: ${args_ref[*]}}"

        return 2
    fi

    if ! pair_valid_id "${args_ref[0]}"; then
        log_error "Invalid pair ID: ${args_ref[0]}"

        return 2
    fi
}

__disable() {
    local pair="$1"
    local service
    local timer
    local file
    local -a timers=()

    service="$(unit_path "$pair")"
    timer="$(unit_path "$pair" timer)"

    if [[ ! -e "$service" && ! -L "$service" && ! -e "$timer" && ! -L "$timer" ]]; then
        log_info "[$pair] no schedule"

        return 0
    fi

    for file in "$service" "$timer"; do
        if [[ -L "$file" ]] || { [[ -e "$file" ]] && ! unit_is_managed "$file"; }; then
            log_error "$file is not managed by rclonex; not touching it"

            return 1
        fi
    done

    if [[ -e "$service" && "$(unit_kind "$service")" == "mount" ]]; then
        log_error "[$pair] has a service, not a schedule; run 'rclonex service disable $pair'"

        return 1
    fi

    # Keep the files when stopping fails, so the schedule can be retried.
    if [[ -e "$timer" ]] && ! unit_disable_now "$pair" timer; then
        log_error "[$pair] systemctl --user disable --now $(unit_name "$pair" timer) failed; the units are kept"
        unit_journal_hint "$pair"

        return 1
    fi

    unit_remove "$pair" timer || return 1
    unit_remove "$pair" || return 1

    unit_list_files timers schedule

    if (( ${#timers[@]} == 0 )); then
        unit_remove_notify || return 1
    fi

    log_success "[$pair] schedule disabled and removed (SCHEDULE stays in the pair file)"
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
    __disable "${args[0]}"
}

main "$@"
