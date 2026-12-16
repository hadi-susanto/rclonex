#!/usr/bin/env bash
set -euo pipefail

# rclonex service restart <pair>: restarts the pair's unit, for example after
# 'rclonex edit'. Started by cmd/service.sh.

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

# shellcheck disable=SC2034,SC2178 # pair_require_kind fills config; args_ref is a nameref
__validate_options() {
    local args_name="$2"
    local -n args_ref="$args_name"
    local -A config=()

    if (( ${#args_ref[@]} != 1 )); then
        log_error "service restart takes one pair${args_ref[*]:+: ${args_ref[*]}}"

        return 2
    fi

    pair_require_kind "${args_ref[0]}" mount config "run as services"
}

__restart() {
    local pair="$1"
    local file

    file="$(unit_path "$pair")"

    if [[ -L "$file" ]] || ! unit_is_managed "$file"; then
        log_error "[$pair] has no rclonex service; run 'rclonex service enable $pair'"

        return 1
    fi

    if [[ "$(unit_kind "$file")" != "mount" ]]; then
        log_error "[$pair] has a schedule, not a service; run 'rclonex schedule restart $pair'"

        return 1
    fi

    if ! unit_restart "$pair"; then
        log_error "[$pair] systemctl --user restart $(unit_name "$pair") failed"
        unit_journal_hint "$pair"

        return 1
    fi

    log_success "[$pair] service restarted"
}

# shellcheck disable=SC2034 # args is filled and read through namerefs
main() {
    local -A options=()
    local -a args=()

    __parse_args options args "$@" || return $?

    if (( options[HELP] )); then
        exec bash "$RCLONEX_CMD/help.sh" service
    fi

    __validate_options options args || return $?
    unit_require_manager || return $?
    __restart "${args[0]}"
}

main "$@"
