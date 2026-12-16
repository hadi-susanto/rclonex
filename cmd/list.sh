#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=lib/log.sh
source "$RCLONEX_LIB/log.sh"
# shellcheck source=lib/table.sh
source "$RCLONEX_LIB/table.sh"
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

    if (( ${#args_ref[@]} > 0 )); then
        log_error "list takes no arguments: ${args_ref[*]}"

        return 2
    fi
}

# Fills state_name with ENABLED/ACTIVE of the pair's service, or of its
# timer when suffix is "timer": "-" without a unit, "?" when the user
# manager cannot be reached. manager_name caches that check (-1 unknown,
# 1 reachable, 0 not).
# shellcheck disable=SC2034,SC2178 # namerefs write to the caller's variables
__service_state() {
    local pair="$1"
    local manager_name="$2"
    local state_name="$3"
    local suffix="${4:-service}"
    local -n manager_ref="$manager_name"
    local -n service_state_ref="$state_name"
    local unit

    service_state_ref=([ENABLED]="-" [ACTIVE]="-")
    unit="$(unit_path "$pair" "$suffix")"

    if [[ ! -e "$unit" ]]; then
        return 0
    fi

    if (( manager_ref < 0 )); then
        manager_ref=0

        if unit_manager_available; then
            manager_ref=1
        fi
    fi

    if (( ! manager_ref )); then
        service_state_ref=([ENABLED]="?" [ACTIVE]="?")

        return 0
    fi

    # A sync pair's unit is its schedule: show the timer (D81).
    unit_state "$pair" "$state_name" "$suffix"
}

# Shows $HOME/... as ~/... for the table only.
__display_path() {
    local path="$1"

    if [[ "$path" == "$HOME/"* ]]; then
        # shellcheck disable=SC2088 # a literal ~ is the intended display
        printf '~/%s\n' "${path#"$HOME/"}"

        return 0
    fi

    printf '%s\n' "$path"
}

# shellcheck disable=SC2034 # args is filled and read through namerefs
main() {
    local -A options=()
    local -a args=()
    local -a pairs=()
    local -a rows=()
    local pair
    local mounted
    local args_shown
    local manager=-1
    local -A state=()

    __parse_args options args "$@" || return $?

    if (( options[HELP] )); then
        exec bash "$RCLONEX_CMD/help.sh" list
    fi

    __validate_options options args || return $?

    pair_list pairs

    if (( ${#pairs[@]} == 0 )); then
        log_info "No pairs configured (see 'rclonex add')"

        return 0
    fi

    rows=($'PAIR\tREMOTE\tLOCAL\tSYNC\tMOUNTED\tENABLED\tACTIVE\tARGS\tSCHEDULE')

    for pair in "${pairs[@]}"; do
        local -A config=()
        local -a pair_args=()

        if ! pair_load "$pair" config pair_args; then
            log_warn "[$pair] invalid, fix it with 'rclonex edit $pair'"
            continue
        fi

        fuse_mount_state "${config[LOCAL]}" mounted

        case "$mounted" in
            mounted) mounted="yes" ;;
            none) mounted="no" ;;
        esac

        if [[ -n "${config[SYNC_MODE]}" ]]; then
            __service_state "$pair" manager state timer
        else
            __service_state "$pair" manager state
        fi

        if (( options[PORCELAIN] )); then
            # ARGS and SCHEDULE are appended, so scripts reading the first
            # fields keep working (D64, D81).
            printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$pair" "${config[REMOTE]}" "${config[LOCAL]}" "${config[SYNC_MODE]}" "$mounted" "${state[ENABLED]}" "${state[ACTIVE]}" "${#pair_args[@]}" "${config[SCHEDULE]}"
            continue
        fi

        args_shown="${#pair_args[@]}"

        if (( args_shown == 0 )); then
            args_shown="-"
        fi

        rows+=("$pair"$'\t'"${config[REMOTE]}"$'\t'"$(__display_path "${config[LOCAL]}")"$'\t'"${config[SYNC_MODE]:--}"$'\t'"$mounted"$'\t'"${state[ENABLED]}"$'\t'"${state[ACTIVE]}"$'\t'"$args_shown"$'\t'"${config[SCHEDULE]:--}")
    done

    if (( ! options[PORCELAIN] && ${#rows[@]} > 1 )); then
        table_render "${rows[@]}"
    fi
}

main "$@"
