#!/usr/bin/env bash
set -euo pipefail

# rclonex log <pair>: shows what the pair's systemd units logged, through
# journalctl --user (D86-D91). Spec: docs/specs/13-log.md.

# shellcheck source=lib/log.sh
source "$RCLONEX_LIB/log.sh"
# shellcheck source=lib/pairs.sh
source "$RCLONEX_LIB/pairs.sh"
# shellcheck source=lib/systemd.sh
source "$RCLONEX_LIB/systemd.sh"

readonly __LOG_DEFAULT_LINES=100

# Options: HELP, FOLLOW, LAST (1/0), LINES and SINCE (empty when not given).
# args gets the pairs; passthrough gets the arguments after --.
# shellcheck disable=SC2034 # namerefs write to the caller's arrays
__parse_args() {
    local options_name="$1"
    local args_name="$2"
    local passthrough_name="$3"
    shift 3

    local -n options_ref="$options_name"
    local -n args_ref="$args_name"
    local -n passthrough_ref="$passthrough_name"

    options_ref=(
        [HELP]=0
        [FOLLOW]=0
        [LAST]=0
        [LINES]=""
        [SINCE]=""
    )
    args_ref=()
    passthrough_ref=()

    while (( $# > 0 )); do
        case "$1" in
            -h | --help)
                options_ref[HELP]=1
                shift
                ;;

            -f | --follow)
                options_ref[FOLLOW]=1
                shift
                ;;

            --last)
                options_ref[LAST]=1
                shift
                ;;

            -n | --lines)
                if (( $# < 2 )); then
                    log_error "$1 needs a value (a number or all)"

                    return 2
                fi

                options_ref[LINES]="$2"
                shift 2
                ;;

            --since)
                if (( $# < 2 )); then
                    log_error "$1 needs a value (journalctl time, such as today or -1h)"

                    return 2
                fi

                options_ref[SINCE]="$2"
                shift 2
                ;;

            --)
                shift
                passthrough_ref=("$@")
                break
                ;;

            -*)
                log_error "Unknown option: $1 (see 'rclonex log --help')"

                return 2
                ;;

            *)
                args_ref+=("$1")
                shift
                ;;
        esac
    done
}

# shellcheck disable=SC2178 # options_ref and args_ref are namerefs
__validate_options() {
    local options_name="$1"
    local args_name="$2"
    local -n options_ref="$options_name"
    local -n args_ref="$args_name"
    local lines="${options_ref[LINES]}"

    if (( ${#args_ref[@]} != 1 )); then
        log_error "Specify exactly one pair (see 'rclonex log --help')"

        return 2
    fi

    if ! pair_valid_id "${args_ref[0]}"; then
        log_error "Invalid pair ID: ${args_ref[0]}"

        return 2
    fi

    if [[ -n "$lines" && "$lines" != "all" && ! "$lines" =~ ^[1-9][0-9]*$ ]]; then
        log_error "--lines must be a positive number or all: $lines"

        return 2
    fi
}

# Appends the options shared by every query (-n, --since, -f, then the
# passthrough arguments) to the array named by journal_name.
# shellcheck disable=SC2178 # namerefs to the caller's arrays
__append_options() {
    local options_name="$1"
    local passthrough_name="$2"
    local journal_name="$3"
    local default_lines="$4"
    local -n options_ref="$options_name"
    local -n passthrough_ref="$passthrough_name"
    local -n journal_ref="$journal_name"
    local lines="${options_ref[LINES]:-$default_lines}"

    if [[ -n "$lines" ]]; then
        journal_ref+=(-n "$lines")
    fi

    if [[ -n "${options_ref[SINCE]}" ]]; then
        journal_ref+=(--since "${options_ref[SINCE]}")
    fi

    if (( options_ref[FOLLOW] )); then
        journal_ref+=(-f)
    fi

    journal_ref+=("${passthrough_ref[@]}")
}

# shellcheck disable=SC2034 # arrays are filled and read through namerefs
main() {
    local -A options=()
    local -a args=()
    local -a passthrough=()
    local -a journal=()
    local pair
    local invocation=""
    local status=0

    __parse_args options args passthrough "$@" || return $?

    if (( options[HELP] )); then
        exec bash "$RCLONEX_CMD/help.sh" log
    fi

    __validate_options options args || return $?

    pair="${args[0]}"

    if ! command -v journalctl > /dev/null 2>&1; then
        log_error "journalctl not found; rclonex log reads the systemd journal"

        return 1
    fi

    if ! pair_exists "$pair" && [[ ! -e "$(unit_path "$pair")" ]]; then
        log_info "[$pair] no pair file and no unit; showing past journal entries"
    fi

    if (( options[LAST] )); then
        unit_last_invocation "$pair" invocation || status=$?

        case "$status" in
            0)
                journal=(journalctl --user
                    "_SYSTEMD_INVOCATION_ID=$invocation" + "USER_INVOCATION_ID=$invocation")
                __append_options options passthrough journal ""
                exec "${journal[@]}"
                ;;

            2)
                log_info "[$pair] no runs of $(unit_name "$pair") in the journal"

                return 0
                ;;

            3)
                log_warn "[$pair] cannot find the latest run (no invocation ID); showing recent lines"
                ;;

            *)
                log_error "[$pair] cannot read the journal of $(unit_name "$pair")"

                return 1
                ;;
        esac
    fi

    journal=(journalctl --user -u "$(unit_name "$pair")" -u "$(unit_name "$pair" timer)")
    __append_options options passthrough journal "$__LOG_DEFAULT_LINES"
    exec "${journal[@]}"
}

main "$@"
