#!/usr/bin/env bash
set -euo pipefail

# rclonex schedule enable <pair> [--schedule SPEC] [--on-ac-power]
# [--random-delay D] [-y]: writes the options to the pair file, shows the
# plan, asks, then writes the units and starts the timer (D73, D74).
# Started by cmd/schedule.sh.

# shellcheck source=lib/log.sh
source "$RCLONEX_LIB/log.sh"
# shellcheck source=lib/pairs.sh
source "$RCLONEX_LIB/pairs.sh"
# shellcheck source=lib/rclone.sh
source "$RCLONEX_LIB/rclone.sh"
# shellcheck source=lib/systemd.sh
source "$RCLONEX_LIB/systemd.sh"
# shellcheck source=lib/schedule.sh
source "$RCLONEX_LIB/schedule.sh"
# shellcheck source=lib/prompt.sh
source "$RCLONEX_LIB/prompt.sh"

# ExecCondition= needs systemd 243 (G5).
readonly __MIN_SYSTEMD=243

# shellcheck disable=SC2034,SC2153 # namerefs write to the caller's arrays
__parse_args() {
    local options_name="$1"
    local args_name="$2"
    shift 2

    local -n options_ref="$options_name"
    local -n args_ref="$args_name"

    options_ref=(
        [HELP]=0
        [YES]=0
        [SCHEDULE]=""
        [AC_POWER]=0
        [RANDOM_DELAY]=""
    )
    args_ref=()

    while (( $# > 0 )); do
        case "$1" in
            --schedule | --random-delay)
                if (( $# < 2 )) || [[ -z "$2" || "$2" == -* ]]; then
                    log_error "Option $1 requires a value"

                    return 2
                fi

                if [[ "$1" == "--schedule" ]]; then
                    options_ref[SCHEDULE]="$2"
                else
                    options_ref[RANDOM_DELAY]="$2"
                fi

                shift 2
                ;;

            --on-ac-power)
                options_ref[AC_POWER]=1
                shift
                ;;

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

# shellcheck disable=SC2034,SC2178 # pair_require_kind fills config; namerefs to the caller's arrays
__validate_options() {
    local options_name="$1"
    local args_name="$2"
    local -n options_ref="$options_name"
    local -n args_ref="$args_name"
    local -A config=()
    local spec

    if (( ${#args_ref[@]} != 1 )); then
        log_error "schedule enable takes one pair${args_ref[*]:+: ${args_ref[*]}}"

        return 2
    fi

    pair_require_kind "${args_ref[0]}" sync config "run on a schedule" || return $?

    if [[ -n "${options_ref[RANDOM_DELAY]}" ]]; then
        pair_validate_input SCHEDULE_RANDOM_DELAY "${options_ref[RANDOM_DELAY]}" || return 2
    fi

    spec="${options_ref[SCHEDULE]:-${config[SCHEDULE]}}"

    if [[ -n "$spec" ]] && ! schedule_valid "$spec"; then
        if [[ -z "${options_ref[SCHEDULE]}" ]]; then
            log_error "[${args_ref[0]}] fix SCHEDULE with 'rclonex edit ${args_ref[0]}', or pass --schedule"
        fi

        return 2
    fi

    if [[ -z "$spec" && ! -t 0 ]]; then
        log_error "[${args_ref[0]}] has no SCHEDULE: set SCHEDULE or pass --schedule"

        return 2
    fi

    if (( ! options_ref[YES] )) && [[ ! -t 0 ]]; then
        log_error "Confirmation required: run in a terminal or pass --yes"

        return 2
    fi
}

# Refuses what must not be scheduled: an old systemd, no rclone, a remote
# missing from rclone's config, or unit files that are not a schedule.
__check_ready() {
    local pair="$1"
    local remote="$2"
    local version=""
    local file
    local status=0

    unit_systemd_version version

    if [[ -n "$version" ]] && (( version < __MIN_SYSTEMD )); then
        log_error "systemd $version is too old for schedules (needs $__MIN_SYSTEMD or newer for ExecCondition=)"

        return 1
    fi

    if ! rclone_available; then
        log_error "rclone not found on PATH (see https://rclone.org/install/)"

        return 1
    fi

    rclone_remote_exists "$remote" || status=$?

    if (( status == 2 )); then
        log_error "[$pair] cannot list rclone remotes"

        return 1
    fi

    if (( status != 0 )); then
        log_error "[$pair] remote '$(rclone_remote_name "$remote")' not found in rclone listremotes"

        return 1
    fi

    for file in "$(unit_path "$pair")" "$(unit_path "$pair" timer)"; do
        if [[ -L "$file" ]] || { [[ -e "$file" ]] && ! unit_is_managed "$file"; }; then
            log_error "$file exists and is not managed by rclonex; not touching it"

            return 1
        fi
    done

    file="$(unit_path "$pair")"

    if [[ -e "$file" && "$(unit_kind "$file")" == "mount" ]]; then
        log_error "[$pair] has a mount service ($file); run 'rclonex service disable $pair' first"

        return 1
    fi
}

# Prints the plan to stderr: the pair, its rclone command, the schedule, and
# the next runs (D73).
# shellcheck disable=SC2034 # run_args and rclone_args are used through namerefs
__print_plan() {
    local config_name="$1"
    local spec="$2"
    local calendar="$3"
    local ac_power="$4"
    local random_delay="$5"
    local -n plan_config_ref="$config_name"
    local -A info=()
    local -a pair_args=()
    local -a run_args=()
    local -a rclone_args=()
    local -a runs=()
    local pair="${plan_config_ref[PAIR]}"
    local mode="${plan_config_ref[SYNC_MODE]}"
    local command_line
    local from
    local to
    local arrow="→"
    local note=""
    local details="$spec ($calendar)"
    local next

    pair_load "$pair" "$config_name" pair_args
    run_args=("${pair_args[@]}")
    pair_sync_mode_info "$mode" info

    if [[ "${info[DIRECTION]}" == "pull" ]]; then
        from="${plan_config_ref[REMOTE]}"
        to="${plan_config_ref[LOCAL]}"
    else
        from="${plan_config_ref[LOCAL]}"
        to="${plan_config_ref[REMOTE]}"
    fi

    if [[ "${info[DIRECTION]}" == "both" ]]; then
        arrow="↔"
    fi

    case "${info[DELETES]}" in
        dest)
            note="  (deletes extra files on $to)"
            ;;

        source)
            note="  (deletes moved files from $from)"
            ;;
    esac

    if [[ "$ac_power" == "true" ]]; then
        details+=", on AC power only"
    fi

    if [[ -n "$random_delay" && "$random_delay" != "0" ]]; then
        details+=", random delay $random_delay"
    fi

    schedule_next_runs "$calendar" 3 runs
    printf -v next '%s, ' "${runs[@]}"
    next="${next%, }"

    rclone_sync_args "$config_name" 0 0 rclone_args run_args
    rclone_command_line rclone_args command_line

    log_info "About to schedule:"
    printf '  %s  %s  %s  %s  %s%s\n' "$pair" "$mode" "$from" "$arrow" "$to" "$note" >&2
    printf '    %s\n' "$command_line" >&2
    printf '  schedule  %s\n' "$details" >&2
    printf '  next      %s\n' "${next:--}" >&2
    log_warn "[$pair] every scheduled run syncs without asking (-y)"

    if [[ "$mode" == "bisync" ]]; then
        log_warn "[$pair] the first bisync run needs 'rclonex sync $pair --resync'; until then every scheduled run fails"
    fi
}

# Writes the options that differ from the pair file (D74).
# shellcheck disable=SC2034 # changes is passed by name to pair_update
__write_keys() {
    local pair="$1"
    local config_name="$2"
    local spec="$3"
    local ac_power="$4"
    local random_delay="$5"
    local -n keys_config_ref="$config_name"
    local -A changes=()

    if [[ "$spec" != "${keys_config_ref[SCHEDULE]}" ]]; then
        changes[SCHEDULE]="$spec"
    fi

    if [[ "$ac_power" != "${keys_config_ref[SCHEDULE_AC_POWER]}" ]]; then
        changes[SCHEDULE_AC_POWER]="$ac_power"
    fi

    if [[ "$random_delay" != "${keys_config_ref[SCHEDULE_RANDOM_DELAY]}" ]]; then
        changes[SCHEDULE_RANDOM_DELAY]="$random_delay"
    fi

    if (( ${#changes[@]} == 0 )); then
        return 0
    fi

    pair_update "$pair" changes || return 1
    log_info "[$pair] saved ${!changes[*]} in $(pair_file "$pair")"
}

# shellcheck disable=SC2034 # args is filled and read through namerefs
main() {
    local -A options=()
    local -a args=()
    local -A config=()
    local -a runs=()
    local pair
    local spec
    local calendar=""
    local ac_power
    local random_delay
    local timer_active=0
    local changed=0

    __parse_args options args "$@" || return $?

    if (( options[HELP] )); then
        exec bash "$RCLONEX_CMD/help.sh" schedule
    fi

    __validate_options options args || return $?

    pair="${args[0]}"
    pair_load "$pair" config || return 1
    unit_require_manager || return $?
    __check_ready "$pair" "${config[REMOTE]}" || return 1

    spec="${options[SCHEDULE]:-${config[SCHEDULE]}}"

    if [[ -z "$spec" ]] && ! ask_valid_text "Schedule (15m, 1h, 1d, 02:30, Mon..Fri 09:00)" "" spec schedule_valid; then
        log_warn "Cancelled; nothing was changed"

        return 1
    fi

    ac_power="${config[SCHEDULE_AC_POWER]}"
    random_delay="${options[RANDOM_DELAY]:-${config[SCHEDULE_RANDOM_DELAY]}}"

    if (( options[AC_POWER] )); then
        ac_power="true"
    fi

    schedule_to_calendar "$spec" calendar || return 1
    __print_plan config "$spec" "$calendar" "$ac_power" "$random_delay"

    if (( ! options[YES] )) && ! ask_confirm "Enable this schedule?" 0; then
        log_warn "Cancelled; nothing was changed"

        return 1
    fi

    __write_keys "$pair" config "$spec" "$ac_power" "$random_delay" || return 1

    if unit_is_active "$pair" timer; then
        timer_active=1
    fi

    unit_write_schedule "$pair" "$RCLONEX_ROOT/rclonex" "$calendar" "$ac_power" "$random_delay" changed || return 1

    if ! unit_enable_now "$pair" timer; then
        log_error "[$pair] systemctl --user enable --now $(unit_name "$pair" timer) failed"
        unit_journal_hint "$pair"

        return 1
    fi

    if (( changed && timer_active )) && ! unit_restart "$pair" timer; then
        log_error "[$pair] systemctl --user restart $(unit_name "$pair" timer) failed"
        unit_journal_hint "$pair"

        return 1
    fi

    schedule_next_runs "$calendar" 1 runs
    log_success "[$pair] schedule enabled: next run ${runs[0]:-as scheduled ($spec)}"
    unit_warn_manager_env
}

main "$@"
