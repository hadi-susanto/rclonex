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

    if (( ${#args_ref[@]} != 1 )); then
        log_error "Specify exactly one pair (see 'rclonex unmount --help')"

        return 2
    fi

    if ! pair_exists "${args_ref[0]}"; then
        log_error "Unknown pair: ${args_ref[0]}"

        return 2
    fi

    if ! pair_load "${args_ref[0]}" config; then
        log_error "[${args_ref[0]}] invalid, fix it with 'rclonex edit ${args_ref[0]}'"

        return 2
    fi
}

# shellcheck disable=SC2034 # args is filled and read through namerefs
main() {
    local -A options=()
    local -a args=()
    local -A config=()
    local pair
    local state=""

    __parse_args options args "$@" || return $?

    if (( options[HELP] )); then
        exec bash "$RCLONEX_CMD/help.sh" unmount
    fi

    __validate_options options args || return $?

    pair="${args[0]}"
    pair_load "$pair" config || return 1

    if unit_mount_active "$pair"; then
        log_error "[$pair] mounted by its service; use 'rclonex service disable|restart $pair'"

        return 1
    fi

    fuse_mount_state "${config[LOCAL]}" state

    if [[ "$state" == "none" ]]; then
        log_info "[$pair] not mounted"

        return 0
    fi

    if [[ "$state" == "stale" ]]; then
        fuse_clear_stale "${config[LOCAL]}" || return 1
        log_success "[$pair] cleared a stale mount at ${config[LOCAL]}"

        return 0
    fi

    if ! fuse_unmount "${config[LOCAL]}"; then
        log_error "[$pair] cannot unmount ${config[LOCAL]}; files may still be open there (close them and retry)"

        return 1
    fi

    log_success "[$pair] unmounted ${config[LOCAL]}"
}

main "$@"
