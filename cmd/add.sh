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
    local key

    options_ref=(
        [HELP]=0
        [REMOTE]=""
        [LOCAL]=""
        [SYNC_MODE]=""
        [FILTER_FROM]=""
        [SCHEDULE]=""
        [SCHEDULE_AC_POWER]=""
        [SCHEDULE_RANDOM_DELAY]=""
        [MOUNT_VOL_NAME]=""
        [MOUNT_CACHE_MODE]=""
        [MOUNT_CACHE_DIR]=""
        [MOUNT_CACHE_MAX_SIZE]=""
        [MOUNT_CACHE_MAX_AGE]=""
    )
    args_ref=()

    while (( $# > 0 )); do
        case "$1" in
            -r | --remote | -l | --local | -s | --sync-mode | -f | --filter-from | \
                --vol-name | --cache-mode | --cache-dir | --cache-max-size | --cache-max-age)
                if (( $# < 2 )) || [[ -z "$2" || "$2" == -* ]]; then
                    log_error "Option $1 requires a value"

                    return 2
                fi

                case "$1" in
                    -r | --remote)
                        key=REMOTE
                        ;;

                    -l | --local)
                        key=LOCAL
                        ;;

                    -s | --sync-mode)
                        key=SYNC_MODE
                        ;;

                    -f | --filter-from)
                        key=FILTER_FROM
                        ;;

                    --vol-name)
                        key=MOUNT_VOL_NAME
                        ;;

                    --cache-mode)
                        key=MOUNT_CACHE_MODE
                        ;;

                    --cache-dir)
                        key=MOUNT_CACHE_DIR
                        ;;

                    --cache-max-size)
                        key=MOUNT_CACHE_MAX_SIZE
                        ;;

                    --cache-max-age)
                        key=MOUNT_CACHE_MAX_AGE
                        ;;
                esac

                options_ref["$key"]="$2"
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

# Returns 0 when any mount flag was given.
__has_mount_flags() {
    local options_name="$1"
    local -n mount_options_ref="$options_name"
    local key

    for key in "${PAIR_MOUNT_KEYS[@]}"; do
        if [[ -n "${mount_options_ref[$key]}" ]]; then
            return 0
        fi
    done

    return 1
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

    for key in REMOTE LOCAL SYNC_MODE FILTER_FROM "${PAIR_MOUNT_KEYS[@]}"; do
        if [[ -z "${options_ref[$key]}" ]]; then
            continue
        fi

        # "none" is the explicit "no sync mode"; it is never written.
        if [[ "$key" == "SYNC_MODE" && "${options_ref[$key]}" == "none" ]]; then
            continue
        fi

        pair_validate_input "$key" "${options_ref[$key]}" || return 2
    done

    if __has_mount_flags "$options_name" && [[ -n "${options_ref[SYNC_MODE]}" && "${options_ref[SYNC_MODE]}" != "none" ]]; then
        log_error "Mount settings only apply to mount pairs: use --sync-mode none or leave it out"

        return 2
    fi

    if [[ -n "${options_ref[REMOTE]}" && -n "${options_ref[LOCAL]}" ]]; then
        return 0
    fi

    if [[ ! -t 0 ]]; then
        log_error "Missing --remote/--local (no terminal to prompt)"

        return 2
    fi
}

# Fills missing values by prompting. Only runs on a terminal.
__prompt_missing() {
    local options_name="$1"
    local -n prompt_options_ref="$options_name"
    local value=""

    if [[ -z "${prompt_options_ref[REMOTE]}" ]]; then
        ask_valid_text "$(pair_key_prompt REMOTE)" "" value pair_validate_input REMOTE || return $?
        prompt_options_ref[REMOTE]="$value"
    fi

    if [[ -z "${prompt_options_ref[LOCAL]}" ]]; then
        ask_valid_text "$(pair_key_prompt LOCAL)" "" value pair_validate_input LOCAL || return $?
        prompt_options_ref[LOCAL]="$value"
    fi

    if [[ -z "${prompt_options_ref[SYNC_MODE]}" ]]; then
        value=""
        ask_choice "$(pair_key_prompt SYNC_MODE)" value none "${PAIR_SYNC_MODES[@]}" || return $?
        prompt_options_ref[SYNC_MODE]="$value"
    fi
}

# Asks for every mount setting, starting empty; an empty answer leaves the
# key out of the file so it keeps following rclonex.conf (D41).
# shellcheck disable=SC2034 # mount_prompt_ref writes to the caller's array
__prompt_mount_settings() {
    local options_name="$1"
    local -n mount_prompt_ref="$options_name"
    local -A defaults=()
    local -A sources=()
    local key
    local label
    local value

    if ! pair_defaults defaults sources; then
        log_warn "rclonex.conf is invalid; showing built-in defaults"
    fi

    for key in "${PAIR_MOUNT_KEYS[@]}"; do
        label="$(pair_key_prompt "$key" "${defaults[$key]}" "${sources[$key]}")"

        if [[ "$key" == "MOUNT_CACHE_MODE" ]]; then
            value="default"
            ask_choice "$label" value default off minimal writes full || return $?

            if [[ "$value" == "default" ]]; then
                value=""
            fi
        else
            value=""
            ask_valid_text "$label" "" value pair_validate_input "$key" || return $?
        fi

        mount_prompt_ref["$key"]="$value"
    done
}

# Prompts on a terminal: missing values, then (for a mount pair given no
# mount flags) the optional mount settings.
__prompt_all() {
    local options_name="$1"
    local mount_flags="$2"
    local -n all_options_ref="$options_name"

    __prompt_missing "$options_name" || return $?

    if (( mount_flags )) || [[ "${all_options_ref[SYNC_MODE]}" != "none" ]]; then
        return 0
    fi

    if ask_confirm "Customize mount settings?" 0; then
        __prompt_mount_settings "$options_name" || return $?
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
    local mount_flags=0
    local key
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

    # A mount flag makes a mount pair, so the sync mode is not asked (D40).
    if __has_mount_flags options; then
        mount_flags=1
        options[SYNC_MODE]="none"
    fi

    if [[ -t 0 ]]; then
        status=0
        __prompt_all options "$mount_flags" || status=$?

        if (( status != 0 )); then
            log_warn "Cancelled; nothing was written"

            return 1
        fi
    fi

    if [[ "${options[SYNC_MODE]}" == "none" ]]; then
        options[SYNC_MODE]=""
    fi

    for key in "${PAIR_KEYS[@]}"; do
        config[$key]="${options[$key]}"
    done

    file="$(pair_write "$pair" config)" || return 1
    log_success "Added pair $pair ($file)"
    log_info "Advanced: extra rclone flags go in $file as $PAIR_ARG_KEY lines, edited by hand (see docs/advanced-features.md)"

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
