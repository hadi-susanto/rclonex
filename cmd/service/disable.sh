#!/usr/bin/env bash
set -euo pipefail

# rclonex service disable <pair>: stops and disables the pair's unit, then
# deletes it. Started by cmd/service.sh.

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
        log_error "service disable takes one pair${args_ref[*]:+: ${args_ref[*]}}"

        return 2
    fi

    if ! pair_valid_id "${args_ref[0]}"; then
        log_error "Invalid pair ID: ${args_ref[0]}"

        return 2
    fi
}

__disable() {
    local pair="$1"
    local file

    file="$(unit_path "$pair")"

    if [[ ! -e "$file" && ! -L "$file" ]]; then
        log_info "[$pair] service not enabled"

        return 0
    fi

    if [[ -L "$file" ]] || ! unit_is_managed "$file"; then
        log_error "$file is not managed by rclonex; not touching it"

        return 1
    fi

    if [[ "$(unit_kind "$file")" != "mount" ]]; then
        log_error "[$pair] has a schedule, not a service; run 'rclonex schedule disable $pair'"

        return 1
    fi

    # Keep the unit when stopping fails, so a running mount keeps it (D16).
    if ! unit_disable_now "$pair"; then
        log_error "[$pair] systemctl --user disable --now $(unit_name "$pair") failed; the unit is kept"
        log_info "[$pair] files may still be open in the mount; close them and retry"
        unit_journal_hint "$pair"

        return 1
    fi

    unit_remove "$pair" || return 1
    log_success "[$pair] service disabled and removed"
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
    __disable "${args[0]}"
}

main "$@"
