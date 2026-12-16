#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=lib/log.sh
source "$RCLONEX_LIB/log.sh"
# shellcheck source=lib/pairs.sh
source "$RCLONEX_LIB/pairs.sh"
# shellcheck source=lib/systemd.sh
source "$RCLONEX_LIB/systemd.sh"
# shellcheck source=lib/prompt.sh
source "$RCLONEX_LIB/prompt.sh"
# shellcheck source=lib/schedule.sh
source "$RCLONEX_LIB/schedule.sh"
# shellcheck source=cmd/edit/interactive.sh
source "$RCLONEX_CMD/edit/interactive.sh"

# The edited copy; removed by the EXIT trap on every path.
__edit_tmp=""

# --set KEY=VALUE and --unset KEY are stored as options[CHANGE:KEY]; an empty
# value unsets the key.
# shellcheck disable=SC2034,SC2153 # namerefs write to the caller's arrays; CHANGES is an option key
__parse_args() {
    local options_name="$1"
    local args_name="$2"
    shift 2

    local -n options_ref="$options_name"
    local -n args_ref="$args_name"
    local key
    local value

    options_ref=(
        [HELP]=0
        [GLOBAL]=0
        [CHANGES]=0
    )
    args_ref=()

    while (( $# > 0 )); do
        case "$1" in
            --set | --unset)
                if (( $# < 2 )) || [[ -z "$2" || "$2" == -* ]]; then
                    log_error "Option $1 requires a value"

                    return 2
                fi

                if [[ "$1" == "--set" ]]; then
                    if [[ "$2" != *=* ]]; then
                        log_error "Option --set expects KEY=VALUE: $2"

                        return 2
                    fi

                    key="${2%%=*}"
                    value="${2#*=}"
                else
                    key="$2"
                    value=""
                fi

                if [[ -n "${options_ref[CHANGE:$key]+set}" ]]; then
                    log_error "$key is given more than once"

                    return 2
                fi

                options_ref[CHANGE:$key]="$value"
                options_ref[CHANGES]=$(( options_ref[CHANGES] + 1 ))
                shift 2
                ;;

            -g | --global)
                options_ref[GLOBAL]=1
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

    if (( options_ref[GLOBAL] )); then
        if (( ${#args_ref[@]} != 0 )); then
            log_error "-g/--global edits rclonex.conf and takes no pair"

            return 2
        fi
    elif (( ${#args_ref[@]} != 1 )); then
        log_error "Specify exactly one pair, or --global (see 'rclonex edit --help')"

        return 2
    elif ! pair_exists "${args_ref[0]}"; then
        log_error "Unknown pair: ${args_ref[0]}"

        return 2
    fi

    # RCLONE_ARG may repeat, so it has no KEY=VALUE form (D60).
    if (( ! options_ref[GLOBAL] )) && [[ -n "${options_ref[CHANGE:$PAIR_ARG_KEY]+set}" ]]; then
        log_error "$PAIR_ARG_KEY is edited by hand in $(pair_file "${args_ref[0]}") (one flag per line)"

        return 2
    fi

    if (( options_ref[CHANGES] )); then
        __validate_changes "$options_name" || return 2

        return 0
    fi

    if [[ ! -t 0 ]]; then
        log_error "edit needs a terminal to ask; use --set KEY=VALUE or --unset KEY without one"

        return 2
    fi
}

# Validates one typed value: SCHEDULE through systemd's calendar check
# (D71), every other key through pair_validate_input.
__valid_input() {
    local key="$1"
    local value="$2"

    if [[ "$key" == "SCHEDULE" && -n "$value" ]]; then
        schedule_valid "$value"

        return $?
    fi

    pair_validate_input "$key" "$value"
}

# Checks each --set/--unset: an allowed key, not a required key being
# unset, and a valid value.
__validate_changes() {
    local options_name="$1"
    local -n changes_options_ref="$options_name"
    local -a allowed=("${PAIR_KEYS[@]}")
    local option
    local key
    local value

    if (( changes_options_ref[GLOBAL] )); then
        allowed=("${PAIR_GLOBAL_KEYS[@]}")
    fi

    for option in "${!changes_options_ref[@]}"; do
        if [[ "$option" != CHANGE:* ]]; then
            continue
        fi

        key="${option#CHANGE:}"
        value="${changes_options_ref[$option]}"

        if [[ " ${allowed[*]} " != *" $key "* ]]; then
            log_error "Unknown key: $key (allowed: ${allowed[*]})"

            return 1
        fi

        if [[ "$key" == "SYNC_MODE" && "$value" == "none" ]]; then
            continue
        fi

        __valid_input "$key" "$value" || return 1
    done
}

# Returns 0 when a change turns a pair that has a unit into a sync pair
# (D15): its service would then refuse to mount it on every start.
__adds_sync_mode_with_unit() {
    local pair="$1"
    local old_mode="$2"
    local new_mode="$3"
    local unit

    unit="$(unit_path "$pair")"

    [[ -z "$old_mode" && -n "$new_mode" ]] && [[ -e "$unit" || -L "$unit" ]] \
        && [[ "$(unit_kind "$unit")" == "mount" ]]
}

# Returns 0 when the pair has a schedule (its timer file exists).
__has_schedule() {
    local pair="$1"
    local timer

    timer="$(unit_path "$pair" timer)"

    [[ -e "$timer" || -L "$timer" ]]
}

# Returns 0 (logged) when the edited pair would break its schedule (D80):
# no SYNC_MODE or no SCHEDULE while the timer exists.
__breaks_schedule() {
    local pair="$1"
    local new_mode="$2"
    local new_schedule="$3"

    __has_schedule "$pair" || return 1

    if [[ -z "$new_mode" ]]; then
        log_error "[$pair] has a schedule; run 'rclonex schedule disable $pair' before removing SYNC_MODE"

        return 0
    fi

    if [[ -z "$new_schedule" ]]; then
        log_error "[$pair] has a schedule; run 'rclonex schedule disable $pair' before removing SCHEDULE"

        return 0
    fi

    return 1
}

__refuse_sync_mode_with_unit() {
    local pair="$1"

    log_error "[$pair] has a service; a sync pair cannot be mounted. Run 'rclonex service disable $pair' before adding SYNC_MODE"
}

# Validates the edited copy. For a pair, old_mode is its SYNC_MODE before the
# edit (for the D15 guard); pair is empty for rclonex.conf.
__copy_valid() {
    local copy="$1"
    local pair="$2"
    local old_mode="$3"
    local -A config=()

    if [[ -z "$pair" ]]; then
        pair_global_valid "$copy"

        return $?
    fi

    pair_load_file "$copy" "$pair" config || return 1

    if __adds_sync_mode_with_unit "$pair" "$old_mode" "${config[SYNC_MODE]}"; then
        __refuse_sync_mode_with_unit "$pair"

        return 1
    fi

    if __breaks_schedule "$pair" "${config[SYNC_MODE]}" "${config[SCHEDULE]}"; then
        return 1
    fi
}

# Fills changes_name from the --set/--unset options and checks them against
# the pair's kind. Returns 2 on a usage error.
# shellcheck disable=SC2034 # set_changes_ref writes to the caller's array
__changes_from_options() {
    local options_name="$1"
    local changes_name="$2"
    local pair="$3"
    local -n set_options_ref="$options_name"
    local -n set_changes_ref="$changes_name"
    local -n set_current_ref="$4"
    local option
    local key
    local new_mode

    set_changes_ref=()

    for option in "${!set_options_ref[@]}"; do
        if [[ "$option" == CHANGE:* ]]; then
            set_changes_ref[${option#CHANGE:}]="${set_options_ref[$option]}"
        fi
    done

    if [[ "${set_changes_ref[SYNC_MODE]:-}" == "none" ]]; then
        set_changes_ref[SYNC_MODE]=""
    fi

    # A value equal to the current one is no change, so the line keeps its
    # quoting.
    for key in "${!set_changes_ref[@]}"; do
        if [[ "${set_changes_ref[$key]}" == "${set_current_ref[$key]:-}" ]]; then
            unset "set_changes_ref[$key]"
        fi
    done

    if [[ -z "$pair" ]]; then
        return 0
    fi

    new_mode="${set_current_ref[SYNC_MODE]:-}"

    if [[ -n "${set_changes_ref[SYNC_MODE]+set}" ]]; then
        new_mode="${set_changes_ref[SYNC_MODE]}"
    fi

    if [[ -z "$new_mode" ]]; then
        for key in "${PAIR_SCHEDULE_KEYS[@]}"; do
            if [[ -n "${set_changes_ref[$key]:-}" ]]; then
                log_error "[$pair] $key only applies to sync pairs; this pair has no SYNC_MODE"

                return 2
            fi
        done

        return 0
    fi

    for key in "${PAIR_MOUNT_KEYS[@]}"; do
        if [[ -n "${set_changes_ref[$key]:-}" ]]; then
            log_error "[$pair] $key only applies to mount pairs; this pair has SYNC_MODE=$new_mode"

            return 2
        fi
    done
}

# Warns after a saved edit of a pair with a schedule (D80): a changed
# SCHEDULE* key needs `schedule restart`; a new sync mode that deletes
# files now runs without asking.
# shellcheck disable=SC2034 # info is filled by pair_sync_mode_info
__warn_schedule() {
    local pair="$1"
    local changes_name="$2"
    local new_mode="$3"
    local -n schedule_changes_ref="$changes_name"
    local -A info=()
    local key

    __has_schedule "$pair" || return 0

    for key in "${PAIR_SCHEDULE_KEYS[@]}"; do
        if [[ -n "${schedule_changes_ref[$key]+set}" ]]; then
            log_warn "[$pair] run 'rclonex schedule restart $pair' to apply the new schedule"

            break
        fi
    done

    if [[ -z "${schedule_changes_ref[SYNC_MODE]+set}" || -z "$new_mode" ]]; then
        return 0
    fi

    pair_sync_mode_info "$new_mode" info

    case "${info[DELETES]}" in
        dest)
            log_warn "[$pair] its schedule now runs $new_mode, which deletes extra files on the destination, without asking"
            ;;

        source)
            log_warn "[$pair] its schedule now runs $new_mode, which deletes moved files from the source, without asking"
            ;;
    esac
}

# Warns about every pair whose running service still uses the old defaults
# (D45).
__warn_active_services() {
    local -a pairs=()
    local -a active=()
    local pair

    pair_list pairs

    for pair in "${pairs[@]}"; do
        if unit_mount_active "$pair"; then
            active+=("$pair")
        fi
    done

    if (( ${#active[@]} > 0 )); then
        log_warn "Running services keep the old settings until restarted: ${active[*]} (run 'rclonex service restart <pair>' for each)"
    fi
}

# Warns about every schedule whose units still hold the old defaults after a
# SCHEDULE* change in rclonex.conf: its timer and service are rebuilt only
# by `schedule restart`.
__warn_schedules() {
    local changes_name="$1"
    local -n global_changes_ref="$changes_name"
    local -a pairs=()
    local -a scheduled=()
    local pair
    local key
    local changed=0

    for key in "${PAIR_SCHEDULE_KEYS[@]}"; do
        if [[ -n "${global_changes_ref[$key]+set}" ]]; then
            changed=1
        fi
    done

    if (( ! changed )); then
        return 0
    fi

    pair_list pairs

    for pair in "${pairs[@]}"; do
        if __has_schedule "$pair"; then
            scheduled+=("$pair")
        fi
    done

    if (( ${#scheduled[@]} > 0 )); then
        log_warn "Schedules keep the old settings until restarted: ${scheduled[*]} (run 'rclonex schedule restart <pair>' for each)"
    fi
}

# Lists the pair's RCLONE_ARG values read-only before the prompts (D65).
__show_rclone_args() {
    local pair="$1"
    local file="$2"
    shift 2

    if (( $# == 0 )); then
        return 0
    fi

    log_info "[$pair] extra rclone flags ($PAIR_ARG_KEY, edited by hand in ${file/#"$HOME"\//\~/}):"
    printf '         %q\n' "$@" >&2
}

# Warns when a change of pair kind keeps RCLONE_ARG values that were written
# for the other rclone command (D65).
__warn_kind_change() {
    local pair="$1"
    local old_mode="$2"
    local new_mode="$3"
    local count="$4"
    local kind="mount"

    if (( count == 0 )); then
        return 0
    fi

    # Only adding or removing SYNC_MODE changes the kind.
    if [[ -n "$old_mode" && -n "$new_mode" ]] || [[ -z "$old_mode" && -z "$new_mode" ]]; then
        return 0
    fi

    if [[ -n "$new_mode" ]]; then
        kind="sync"
    fi

    log_warn "[$pair] has $count $PAIR_ARG_KEY line(s); check they fit the new $kind command"
}

__cleanup() {
    if [[ -n "$__edit_tmp" ]]; then
        rm -f -- "$__edit_tmp"
    fi
}

# shellcheck disable=SC2034 # arrays are used through namerefs
main() {
    local -A options=()
    local -a args=()
    local -A current=()
    local -A answers=()
    local -A changes=()
    local -a pair_args=()
    local pair=""
    local file
    local name
    local keys_name=PAIR_KEYS
    local args_name=""
    local new_mode
    local key
    local status

    __parse_args options args "$@" || return $?

    if (( options[HELP] )); then
        exec bash "$RCLONEX_CMD/help.sh" edit
    fi

    __validate_options options args || return $?

    if (( options[GLOBAL] )); then
        file="$(pair_global_file)"
        name="rclonex.conf"
        keys_name=PAIR_GLOBAL_KEYS

        # A missing rclonex.conf is created from the commented template (D44).
        pair_global_create || return 1
    else
        pair="${args[0]}"
        file="$(pair_file "$pair")"
        name="pair $pair"
        args_name=pair_args
    fi

    if ! __edit_tmp="$(mktemp "${file%/*}/.${file##*/}.edit.XXXXXX")"; then
        log_error "Cannot create a temporary copy next to $file"

        return 1
    fi

    if ! pair_read_values "$file" current "$keys_name" "$args_name"; then
        log_error "Fix $file by hand, then run 'rclonex check${pair:+ $pair}'"

        return 1
    fi

    if (( options[CHANGES] )); then
        __changes_from_options options changes "$pair" current || return $?
    else
        for key in "${!current[@]}"; do
            answers[$key]="${current[$key]}"
        done

        status=0

        if [[ -n "$pair" ]]; then
            __show_rclone_args "$pair" "$file" "${pair_args[@]}"
            __ask_pair "$pair" answers || status=$?
        else
            __ask_global answers || status=$?
        fi

        if (( status != 0 )); then
            log_warn "Cancelled; nothing was changed"

            return 1
        fi

        if ! __diff_answers current answers changes "$keys_name"; then
            log_info "No changes"

            return 0
        fi

        if ! ask_confirm "Save these changes to $name?" 1; then
            log_warn "Changes discarded; nothing was changed"

            return 1
        fi
    fi

    pair_apply_changes "$file" "$__edit_tmp" changes "$keys_name" || return 1

    if cmp -s -- "$file" "$__edit_tmp"; then
        log_info "No changes"

        return 0
    fi

    if ! __copy_valid "$__edit_tmp" "$pair" "${current[SYNC_MODE]:-}"; then
        log_error "Nothing was changed"

        return 1
    fi

    if ! mv -f -- "$__edit_tmp" "$file"; then
        log_error "Cannot save $file"

        return 1
    fi

    __edit_tmp=""
    log_success "Saved $name"

    if [[ -z "$pair" ]]; then
        __warn_active_services
        __warn_schedules changes

        return 0
    fi

    new_mode="${current[SYNC_MODE]:-}"

    if [[ -n "${changes[SYNC_MODE]+set}" ]]; then
        new_mode="${changes[SYNC_MODE]}"
    fi

    __warn_kind_change "$pair" "${current[SYNC_MODE]:-}" "$new_mode" "${#pair_args[@]}"
    __warn_schedule "$pair" changes "$new_mode"

    if unit_mount_active "$pair"; then
        log_warn "[$pair] its service is running; run 'rclonex service restart $pair' to apply the change"
    fi

    log_info "Advanced: extra rclone flags go in $file as $PAIR_ARG_KEY lines, edited by hand (see docs/advanced-features.md)"
}

trap '__cleanup' EXIT

main "$@"
