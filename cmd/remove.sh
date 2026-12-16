#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=lib/log.sh
source "$RCLONEX_LIB/log.sh"
# shellcheck source=lib/pairs.sh
source "$RCLONEX_LIB/pairs.sh"
# shellcheck source=lib/fuse.sh
source "$RCLONEX_LIB/fuse.sh"
# shellcheck source=lib/systemd.sh
source "$RCLONEX_LIB/systemd.sh"
# shellcheck source=lib/prompt.sh
source "$RCLONEX_LIB/prompt.sh"

# shellcheck disable=SC2034 # namerefs write to the caller's arrays
__parse_args() {
    local options_name="$1"
    local args_name="$2"
    shift 2

    local -n options_ref="$options_name"
    local -n args_ref="$args_name"

    options_ref=(
        [HELP]=0
        [YES]=0
    )
    args_ref=()

    while (( $# > 0 )); do
        case "$1" in
            -y | --yes)
                options_ref[YES]=1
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

# shellcheck disable=SC2178 # namerefs to the caller's arrays
__validate_options() {
    local options_name="$1"
    local args_name="$2"
    local -n options_ref="$options_name"
    local -n args_ref="$args_name"

    if (( ${#args_ref[@]} != 1 )); then
        log_error "Specify exactly one pair (see 'rclonex remove --help')"

        return 2
    fi

    if ! pair_exists "${args_ref[0]}"; then
        log_error "Unknown pair: ${args_ref[0]}"

        return 2
    fi

    if (( ! options_ref[YES] )) && [[ ! -t 0 ]]; then
        log_error "Confirmation required: run in a terminal or pass --yes"

        return 2
    fi
}

# shellcheck disable=SC2034 # args is filled and read through namerefs
main() {
    local -A options=()
    local -a args=()
    local -A config=()
    local pair
    local file
    local unit

    __parse_args options args "$@" || return $?

    if (( options[HELP] )); then
        exec bash "$RCLONEX_CMD/help.sh" remove
    fi

    __validate_options options args || return $?

    pair="${args[0]}"
    file="$(pair_file "$pair")"
    unit="$(unit_path "$pair")"

    # A schedule always has its service file too: enable writes it before
    # the timer, and disable removes it after the timer.
    if [[ -e "$unit" || -L "$unit" ]]; then
        if [[ "$(unit_kind "$unit")" == "schedule" ]]; then
            log_error "[$pair] has a schedule; run 'rclonex schedule disable $pair' first"
        else
            log_error "[$pair] has a service unit ($unit); run 'rclonex service disable $pair' first"
        fi

        return 1
    fi

    if ! pair_load "$pair" config; then
        log_warn "[$pair] the pair file is invalid, so its mount state is unknown"
    elif fuse_is_mounted "${config[LOCAL]}"; then
        log_error "[$pair] ${config[LOCAL]} is mounted; run 'rclonex unmount $pair' first"

        return 1
    fi

    if (( ! options[YES] )) && ! ask_confirm "Remove pair $pair? Files in LOCAL and on the remote are not touched." 0; then
        log_warn "Cancelled; $file is unchanged"

        return 1
    fi

    if ! rm -- "$file"; then
        log_error "Cannot remove $file"

        return 1
    fi

    log_success "Removed pair $pair"
}

main "$@"
