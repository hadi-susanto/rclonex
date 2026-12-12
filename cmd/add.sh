#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=lib/log.sh
source "$RCLONEX_LIB/log.sh"
# shellcheck source=lib/pairs.sh
source "$RCLONEX_LIB/pairs.sh"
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
        [REMOTE]=""
        [LOCAL]=""
        [SYNC_MODE]=""
        [FILTER_FROM]=""
    )
    args_ref=()

    while (( $# > 0 )); do
        case "$1" in
            -r | --remote | -l | --local | -s | --sync-mode | -f | --filter-from)
                if (( $# < 2 )) || [[ -z "$2" || "$2" == -* ]]; then
                    log_error "Option $1 requires a value"

                    return 2
                fi

                case "$1" in
                    -r | --remote)
                        options_ref[REMOTE]="$2"
                        ;;

                    -l | --local)
                        options_ref[LOCAL]="$2"
                        ;;

                    -s | --sync-mode)
                        options_ref[SYNC_MODE]="$2"
                        ;;

                    -f | --filter-from)
                        options_ref[FILTER_FROM]="$2"
                        ;;
                esac

                shift 2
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
    local key

    if (( ${#args_ref[@]} != 1 )); then
        log_error "Specify exactly one pair ID (see 'rclonex add --help')"

        return 2
    fi

    if ! pair_valid_id "${args_ref[0]}"; then
        log_error "Invalid pair ID: ${args_ref[0]} (letters, digits, _ and -, starting with a letter or digit)"

        return 2
    fi

    for key in REMOTE LOCAL SYNC_MODE FILTER_FROM; do
        if [[ -z "${options_ref[$key]}" ]]; then
            continue
        fi

        # "none" is the explicit "no sync mode"; it is never written.
        if [[ "$key" == "SYNC_MODE" && "${options_ref[$key]}" == "none" ]]; then
            continue
        fi

        __validate_value "$key" "${options_ref[$key]}" || return 2
    done

    if [[ -n "${options_ref[REMOTE]}" && -n "${options_ref[LOCAL]}" ]]; then
        return 0
    fi

    if [[ ! -t 0 ]]; then
        log_error "Missing --remote/--local (no terminal to prompt)"

        return 2
    fi
}

# Validates a value as typed by the user (path keys are expanded first).
__validate_value() {
    local key="$1"
    local value="$2"

    if [[ "$key" == "LOCAL" || "$key" == "FILTER_FROM" ]]; then
        value="$(pair_expand_path "$value")"
    fi

    pair_validate_value "$key" "$value"
}

# Asks for a value until it validates. Returns 1 when the user cancels.
# shellcheck disable=SC2034 # ask_value_ref writes to the caller's variable
__ask_value() {
    local key="$1"
    local prompt="$2"
    local result_name="$3"
    local -n ask_value_ref="$result_name"
    local answer

    while true; do
        answer=""
        ask_text "$prompt" "" answer || return $?

        if [[ -n "$answer" ]] && __validate_value "$key" "$answer"; then
            ask_value_ref="$answer"

            return 0
        fi

        if [[ -z "$answer" ]]; then
            log_warn "$key is required"
        fi
    done
}

# Fills missing values by prompting. Only runs on a terminal.
__prompt_missing() {
    local options_name="$1"
    local -n prompt_options_ref="$options_name"
    local value=""

    if [[ -z "${prompt_options_ref[REMOTE]}" ]]; then
        __ask_value REMOTE "Remote (name:path, e.g. onedrive:Documents)" value || return $?
        prompt_options_ref[REMOTE]="$value"
    fi

    if [[ -z "${prompt_options_ref[LOCAL]}" ]]; then
        __ask_value LOCAL "Local directory (absolute, ~/ allowed)" value || return $?
        prompt_options_ref[LOCAL]="$value"
    fi

    if [[ -z "${prompt_options_ref[SYNC_MODE]}" ]]; then
        ask_choice "Sync mode (used by 'rclonex sync')" value none "${PAIR_SYNC_MODES[@]}" || return $?
        prompt_options_ref[SYNC_MODE]="$value"
    fi
}

# shellcheck disable=SC2034 # args is filled and read through namerefs
main() {
    local -A options=()
    local -a args=()
    local -A config=()
    local pair
    local file
    local local_dir
    local filter_file
    local status

    __parse_args options args "$@" || return $?

    if (( options[HELP] )); then
        exec bash "$RCLONEX_CMD/help.sh" add
    fi

    __validate_options options args || return $?

    pair="${args[0]}"

    if pair_exists "$pair" || [[ -e "$(pair_file "$pair")" ]]; then
        log_error "Pair already exists: $pair (use 'rclonex edit $pair')"

        return 1
    fi

    if [[ -t 0 ]]; then
        status=0
        __prompt_missing options || status=$?

        if (( status != 0 )); then
            log_warn "Cancelled; nothing was written"

            return 1
        fi
    fi

    if [[ "${options[SYNC_MODE]}" == "none" ]]; then
        options[SYNC_MODE]=""
    fi

    config=(
        [REMOTE]="${options[REMOTE]}"
        [LOCAL]="${options[LOCAL]}"
        [SYNC_MODE]="${options[SYNC_MODE]}"
        [FILTER_FROM]="${options[FILTER_FROM]}"
    )

    file="$(pair_write "$pair" config)" || return 1
    log_success "Added pair $pair ($file)"

    local_dir="$(pair_expand_path "${options[LOCAL]}")"

    if [[ ! -d "$local_dir" ]]; then
        log_warn "LOCAL $local_dir does not exist yet"
    fi

    if [[ -n "${options[FILTER_FROM]}" ]]; then
        filter_file="$(pair_expand_path "${options[FILTER_FROM]}")"

        if [[ ! -f "$filter_file" ]]; then
            log_warn "FILTER_FROM $filter_file does not exist yet"
        fi
    fi
}

main "$@"
