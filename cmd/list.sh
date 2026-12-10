#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=lib/log.sh
source "$RCLONEX_LIB/log.sh"
# shellcheck source=lib/color.sh
source "$RCLONEX_LIB/color.sh"
# shellcheck source=lib/pairs.sh
source "$RCLONEX_LIB/pairs.sh"
# shellcheck source=lib/fuse.sh
source "$RCLONEX_LIB/fuse.sh"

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

# Prints rows (tab-separated fields) as an aligned table with a bold header.
__render_table() {
    local -a rows=("$@")
    local -a widths=()
    local -a fields=()
    local row
    local index
    local line
    local bold
    local reset

    for row in "${rows[@]}"; do
        IFS=$'\t' read -r -a fields <<< "$row"

        for index in "${!fields[@]}"; do
            if (( ${#fields[$index]} > ${widths[$index]:-0} )); then
                widths[index]=${#fields[$index]}
            fi
        done
    done

    bold="$(color_code 1 bold)"
    reset="$(color_code 1 reset)"

    for index in "${!rows[@]}"; do
        IFS=$'\t' read -r -a fields <<< "${rows[$index]}"
        line=""

        for row in "${!fields[@]}"; do
            if (( row == ${#fields[@]} - 1 )); then
                line+="${fields[$row]}"
            else
                line+="$(printf '%-*s  ' "${widths[$row]}" "${fields[$row]}")"
            fi
        done

        if (( index == 0 )); then
            printf '%s%s%s\n' "$bold" "$line" "$reset"
        else
            printf '%s\n' "$line"
        fi
    done
}

# shellcheck disable=SC2034 # args is filled and read through namerefs
main() {
    local -A options=()
    local -a args=()
    local -a pairs=()
    local -a rows=()
    local pair
    local mounted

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

    rows=($'PAIR\tREMOTE\tLOCAL\tSYNC\tMOUNTED')

    for pair in "${pairs[@]}"; do
        local -A config=()

        if ! pair_load "$pair" config; then
            log_warn "[$pair] invalid, fix it with 'rclonex edit $pair'"
            continue
        fi

        mounted="no"

        if fuse_is_mounted "${config[LOCAL]}"; then
            mounted="yes"
        fi

        if (( options[PORCELAIN] )); then
            printf '%s\t%s\t%s\t%s\t%s\n' "$pair" "${config[REMOTE]}" "${config[LOCAL]}" "${config[SYNC_MODE]}" "$mounted"
            continue
        fi

        rows+=("$pair"$'\t'"${config[REMOTE]}"$'\t'"$(__display_path "${config[LOCAL]}")"$'\t'"${config[SYNC_MODE]:--}"$'\t'"$mounted")
    done

    if (( ! options[PORCELAIN] && ${#rows[@]} > 1 )); then
        __render_table "${rows[@]}"
    fi
}

main "$@"
