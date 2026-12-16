#!/usr/bin/env bash
set -euo pipefail

# rclonex schedule ready <pair>: the ExecCondition= of a schedule service.
# Exit 1 skips this run without a failure notice: only when the configured
# remote is unreachable or another sync holds the pair's lock (D77, G1).
# Every other problem exits 0, so sync runs and fails loudly. Started by
# cmd/schedule.sh.

# shellcheck source=lib/log.sh
source "$RCLONEX_LIB/log.sh"
# shellcheck source=lib/pairs.sh
source "$RCLONEX_LIB/pairs.sh"
# shellcheck source=lib/rclone.sh
source "$RCLONEX_LIB/rclone.sh"
# shellcheck source=lib/lock.sh
source "$RCLONEX_LIB/lock.sh"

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
        log_error "schedule ready takes one pair${args_ref[*]:+: ${args_ref[*]}}"

        return 2
    fi
}

# Returns 1 when this run should be skipped (logged as a warning).
__ready() {
    local pair="$1"
    local -A config=()
    local fd=""
    local holder=""
    local status=0

    pair_load "$pair" config 2>/dev/null || return 0
    rclone_available || return 0

    if rclone_remote_exists "${config[REMOTE]}" && ! rclone_remote_reachable "${config[REMOTE]}"; then
        log_warn "[$pair] remote '$(rclone_remote_name "${config[REMOTE]}")' unreachable; skipping this run"

        return 1
    fi

    lock_acquire "sync-$pair" fd holder 2>/dev/null || status=$?

    if (( status == 1 )); then
        log_warn "[$pair] already syncing${holder:+ (PID $holder)}; skipping this run"

        return 1
    fi

    if (( status == 0 )); then
        lock_release "$fd"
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
    __ready "${args[0]}"
}

main "$@"
