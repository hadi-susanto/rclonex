#!/usr/bin/env bash
set -euo pipefail

# rclonex schedule status [<pair>] [--porcelain]: the state of every rclonex
# schedule, or of one pair's (D82). Started by cmd/schedule.sh.

# shellcheck source=lib/log.sh
source "$RCLONEX_LIB/log.sh"
# shellcheck source=lib/pairs.sh
source "$RCLONEX_LIB/pairs.sh"
# shellcheck source=lib/systemd.sh
source "$RCLONEX_LIB/systemd.sh"
# shellcheck source=lib/table.sh
source "$RCLONEX_LIB/table.sh"

# shellcheck disable=SC2034,SC2153 # namerefs write to the caller's arrays
__parse_args() {
    local options_name="$1"
    local args_name="$2"
    shift 2

    local -n options_ref="$options_name"
    local -n args_ref="$args_name"

    options_ref=(
        [HELP]=0
        [PORCELAIN]=0
    )
    args_ref=()

    while (( $# > 0 )); do
        case "$1" in
            --porcelain)
                options_ref[PORCELAIN]=1
                shift
                ;;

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

    if (( ${#args_ref[@]} > 1 )); then
        log_error "schedule status takes at most one pair: ${args_ref[*]}"

        return 2
    fi

    if (( ${#args_ref[@]} == 1 )) && ! pair_valid_id "${args_ref[0]}"; then
        log_error "Invalid pair ID: ${args_ref[0]}"

        return 2
    fi
}

# Prints the state of one schedule (its timer file) as a tab-separated row.
# shellcheck disable=SC2034 # pair_load fills config
__status_row() {
    local file="$1"
    local pair
    local managed="no"
    local pair_state="orphan"
    local schedule="-"
    local -A state=()
    local -A info=()
    local -A config=()

    pair="$(unit_pair_name "$file")"

    if [[ ! -L "$file" ]] && unit_is_managed "$file"; then
        managed="yes"
    fi

    if pair_exists "$pair"; then
        pair_state="invalid"

        if pair_load "$pair" config 2>/dev/null; then
            pair_state="ok"
            schedule="${config[SCHEDULE]:--}"
        fi
    fi

    unit_state "$pair" state timer
    unit_timer_info "$pair" info
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$pair" "${state[ENABLED]}" "${info[NEXT]}" "${info[LAST]}" \
        "${info[RESULT]}" "$schedule" "$pair_state" "$managed"
}

__status() {
    local pair="$1"
    local porcelain="$2"
    local -a files=()
    local -a rows=()
    local file

    if [[ -n "$pair" ]]; then
        file="$(unit_path "$pair" timer)"

        if [[ -e "$file" || -L "$file" ]]; then
            files=("$file")
        fi
    else
        unit_list_files files schedule
    fi

    if (( ${#files[@]} == 0 )); then
        log_info "No rclonex schedules${pair:+ for $pair} (see 'rclonex schedule enable')"

        return 0
    fi

    for file in "${files[@]}"; do
        if (( porcelain )); then
            __status_row "$file"
        else
            rows+=("$(__status_row "$file")")
        fi
    done

    if (( ! porcelain )); then
        table_render $'PAIR\tENABLED\tNEXT RUN\tLAST RUN\tRESULT\tSCHEDULE\tPAIR FILE\tMANAGED' "${rows[@]}"
    fi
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
    __status "${args[0]:-}" "${options[PORCELAIN]}"
}

main "$@"
