#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=lib/log.sh
source "$RCLONEX_LIB/log.sh"
# shellcheck source=lib/color.sh
source "$RCLONEX_LIB/color.sh"
# shellcheck source=lib/pairs.sh
source "$RCLONEX_LIB/pairs.sh"
# shellcheck source=lib/rclone.sh
source "$RCLONEX_LIB/rclone.sh"
# shellcheck source=lib/fuse.sh
source "$RCLONEX_LIB/fuse.sh"
# shellcheck source=lib/systemd.sh
source "$RCLONEX_LIB/systemd.sh"
# shellcheck source=lib/schedule.sh
source "$RCLONEX_LIB/schedule.sh"

# ExecCondition= in schedule units needs systemd 243 (G5).
readonly __MIN_SYSTEMD_SCHEDULE=243

# shellcheck disable=SC2034,SC2153 # namerefs write to the caller's arrays
__parse_args() {
    local options_name="$1"
    local args_name="$2"
    shift 2

    local -n options_ref="$options_name"
    local -n args_ref="$args_name"

    options_ref=(
        [HELP]=0
        [OFFLINE]=0
    )
    args_ref=()

    while (( $# > 0 )); do
        case "$1" in
            --offline)
                options_ref[OFFLINE]=1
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

    if (( ${#args_ref[@]} > 1 )); then
        log_error "check takes at most one pair: ${args_ref[*]}"

        return 2
    fi

    if (( ${#args_ref[@]} == 1 )) && ! pair_exists "${args_ref[0]}"; then
        log_error "Unknown pair: ${args_ref[0]}"

        return 2
    fi
}

# Prints one check line to stdout and counts it.
# shellcheck disable=SC2178 # counts_ref is a nameref to the caller's array
__report() {
    local counts_name="$1"
    local status="$2"
    local message="$3"
    local -n counts_ref="$counts_name"
    local color
    local count

    case "$status" in
        OK) color="green" ;;
        WARN) color="yellow" ;;
        FAIL) color="red" ;;
        *) color="dim" ;;
    esac

    count="${counts_ref[$status]}"
    counts_ref["$status"]=$(( count + 1 ))
    printf '%s%s%s%*s  %s\n' "$(color_code 1 "$color")" "$status" "$(color_code 1 reset)" $(( 4 - ${#status} )) "" "$message"
}

# Explains why pairs.d ignores a *.conf entry.
__skip_reason() {
    local file="$1"
    local id="${file##*/}"

    id="${id%.conf}"

    if [[ -L "$file" ]]; then
        printf 'symlink\n'
    elif [[ "$id" == .* ]]; then
        printf 'dotfile\n'
    elif [[ ! -f "$file" ]]; then
        printf 'not a regular file\n'
    else
        printf 'invalid pair ID\n'
    fi
}

__check_rclone() {
    local counts_name="$1"
    local version=""

    if ! rclone_available; then
        __report "$counts_name" FAIL "rclone not found on PATH"

        return 1
    fi

    if rclone_version version; then
        __report "$counts_name" OK "rclone $version"
    else
        __report "$counts_name" WARN "rclone (unknown version)"
    fi
}

__check_fuse() {
    local counts_name="$1"
    local bin=""

    if fuse_unmount_bin bin; then
        __report "$counts_name" OK "$bin"
    else
        __report "$counts_name" FAIL "neither fusermount3 nor fusermount found (install the fuse3 package)"
    fi

    if command -v mountpoint > /dev/null 2>&1; then
        __report "$counts_name" OK "mountpoint"
    else
        __report "$counts_name" FAIL "mountpoint not found (part of util-linux)"
    fi
}

# flock is required: sync refuses to run a pair it cannot lock (D68).
__check_flock() {
    local counts_name="$1"

    if command -v flock > /dev/null 2>&1; then
        __report "$counts_name" OK "flock"
    else
        __report "$counts_name" FAIL "flock not found (part of util-linux); sync cannot lock pairs"
    fi
}

# Warns about MOUNT_* keys a sync pair sets in its own file (D13).
__check_sync_pair_keys() {
    local counts_name="$1"
    local pair="$2"
    local -a keys=()
    local -a mount_keys=()
    local key

    pair_file_keys "$pair" keys || return 0

    for key in "${keys[@]}"; do
        if [[ "$key" == MOUNT_* ]]; then
            mount_keys+=("$key")
        fi
    done

    if (( ${#mount_keys[@]} > 0 )); then
        __report "$counts_name" WARN "$pair: ${mount_keys[*]} have no effect on a sync pair"
    fi
}

# Fails a sync pair that has a managed unit (D15): its service cannot mount
# it. A hand edit that adds SYNC_MODE leaves the pair in this state.
__check_sync_pair_unit() {
    local counts_name="$1"
    local pair="$2"
    local unit

    unit="$(unit_path "$pair")"

    if [[ -f "$unit" && ! -L "$unit" ]] && unit_is_managed "$unit" && [[ "$(unit_kind "$unit")" == "mount" ]]; then
        __report "$counts_name" FAIL "$pair: sync pair has a service, which cannot mount it (run 'rclonex service disable $pair', or 'rclonex edit $pair --unset SYNC_MODE')"
    fi
}

# Warns about SCHEDULE* keys a mount pair sets in its file, and fails a
# mount pair that has schedule units (D81).
__check_mount_pair_schedule() {
    local counts_name="$1"
    local pair="$2"
    local -a keys=()
    local -a schedule_keys=()
    local key
    local timer

    if pair_file_keys "$pair" keys; then
        for key in "${keys[@]}"; do
            if [[ "$key" == SCHEDULE* ]]; then
                schedule_keys+=("$key")
            fi
        done
    fi

    if (( ${#schedule_keys[@]} > 0 )); then
        __report "$counts_name" WARN "$pair: ${schedule_keys[*]} have no effect on a mount pair"
    fi

    timer="$(unit_path "$pair" timer)"

    if [[ -e "$timer" || -L "$timer" ]]; then
        __report "$counts_name" FAIL "$pair: mount pair has a schedule, which cannot sync it (run 'rclonex schedule disable $pair')"
    fi
}

# Checks a sync pair's SCHEDULE and, when its schedule is enabled, that the
# units match what the pair file builds (D81).
__check_sync_pair_schedule() {
    local counts_name="$1"
    local config_name="$2"
    local -n schedule_config_ref="$config_name"
    local pair="${schedule_config_ref[PAIR]}"
    local spec="${schedule_config_ref[SCHEDULE]}"
    local timer
    local calendar=""
    local error=""
    local has_timer=0

    timer="$(unit_path "$pair" timer)"

    if [[ -e "$timer" || -L "$timer" ]]; then
        has_timer=1
    fi

    if [[ -z "$spec" ]]; then
        if (( has_timer )); then
            __report "$counts_name" FAIL "$pair: has a schedule but no SCHEDULE; every run uses the old units (set SCHEDULE, or run 'rclonex schedule disable $pair')"
        fi

        return 0
    fi

    if ! schedule_to_calendar "$spec" calendar error; then
        if [[ "$error" == systemd-analyze* ]]; then
            __report "$counts_name" SKIP "$pair: SCHEDULE $spec ($error)"
        else
            __report "$counts_name" FAIL "$pair: SCHEDULE $error"
        fi

        return 0
    fi

    if (( ! has_timer )); then
        __report "$counts_name" INFO "$pair: SCHEDULE $spec is set but not enabled (run 'rclonex schedule enable $pair')"

        return 0
    fi

    if [[ -L "$timer" ]] || ! unit_is_managed "$timer"; then
        return 0
    fi

    if unit_schedule_matches "$pair" "$RCLONEX_ROOT/rclonex" "$calendar" \
        "${schedule_config_ref[SCHEDULE_AC_POWER]}" "${schedule_config_ref[SCHEDULE_RANDOM_DELAY]}"; then
        __report "$counts_name" OK "$pair: schedule $spec ($calendar)"
    else
        __report "$counts_name" WARN "$pair: schedule units differ from the pair file (run 'rclonex schedule restart $pair')"
    fi

    if [[ -d "$timer.d" ]]; then
        __report "$counts_name" INFO "$pair: the timer has drop-ins in $timer.d (systemctl --user edit)"
    fi
}

__check_global() {
    local counts_name="$1"
    local file

    file="$(pair_global_file)"

    if [[ ! -e "$file" ]]; then
        return 0
    fi

    if pair_global_valid; then
        __report "$counts_name" OK "rclonex.conf"
    else
        __report "$counts_name" FAIL "rclonex.conf is invalid (see errors above)"
    fi
}

__check_skipped_files() {
    local counts_name="$1"
    local -a files=()
    local file

    pair_skipped_files files

    for file in "${files[@]}"; do
        __report "$counts_name" WARN "pairs.d/${file##*/} ignored ($(__skip_reason "$file"))"
    done
}

# Runs the remote checks of one pair. state_name tracks, across pairs,
# whether rclone is usable and whether the listing failure was reported.
# shellcheck disable=SC2178 # namerefs to the caller's arrays
__check_remote() {
    local counts_name="$1"
    local state_name="$2"
    local pair="$3"
    local remote="$4"
    local offline="$5"
    local -n remote_state_ref="$state_name"
    local name
    local status=0

    name="$(rclone_remote_name "$remote")"

    if (( ! remote_state_ref[RCLONE] )); then
        __report "$counts_name" SKIP "$pair: remote '$name' (rclone not found)"

        return 0
    fi

    rclone_remote_exists "$remote" || status=$?

    if (( status == 2 )); then
        if (( ! remote_state_ref[LIST_REPORTED] )); then
            __report "$counts_name" FAIL "rclone listremotes failed"
            remote_state_ref[LIST_REPORTED]=1
        fi

        __report "$counts_name" SKIP "$pair: remote '$name' (cannot list remotes)"

        return 0
    fi

    if (( status != 0 )); then
        __report "$counts_name" FAIL "$pair: remote '$name' not found in rclone listremotes"

        return 0
    fi

    __report "$counts_name" OK "$pair: remote '$name' configured"

    if (( offline )); then
        __report "$counts_name" SKIP "$pair: reachability (--offline)"
    elif rclone_remote_reachable "$remote"; then
        __report "$counts_name" OK "$pair: remote '$name' reachable"
    else
        __report "$counts_name" FAIL "$pair: remote '$name' unreachable"
    fi
}

__check_local() {
    local counts_name="$1"
    local pair="$2"
    local dir="$3"

    if [[ -d "$dir" && -w "$dir" ]]; then
        __report "$counts_name" OK "$pair: LOCAL $dir"
    elif [[ -d "$dir" ]]; then
        __report "$counts_name" FAIL "$pair: LOCAL $dir is not writable"
    elif [[ -e "$dir" || -L "$dir" ]]; then
        __report "$counts_name" FAIL "$pair: LOCAL $dir exists but is not a directory"
    else
        __report "$counts_name" WARN "$pair: LOCAL $dir does not exist yet"
    fi
}

__check_pair() {
    local counts_name="$1"
    local state_name="$2"
    local pair="$3"
    local offline="$4"
    local -A config=()
    local -a pair_args=()
    local mount_state=""

    if ! pair_load "$pair" config pair_args; then
        __report "$counts_name" FAIL "$pair: pair file is invalid (see errors above)"

        return 0
    fi

    __report "$counts_name" OK "$pair: pair file"
    __check_remote "$counts_name" "$state_name" "$pair" "${config[REMOTE]}" "$offline"
    fuse_mount_state "${config[LOCAL]}" mount_state

    # A stale LOCAL cannot be stat'ed; its WARN line below says why.
    if [[ "$mount_state" != "stale" ]]; then
        __check_local "$counts_name" "$pair" "${config[LOCAL]}"
    fi

    if [[ -n "${config[FILTER_FROM]}" ]]; then
        if [[ -f "${config[FILTER_FROM]}" && -r "${config[FILTER_FROM]}" ]]; then
            __report "$counts_name" OK "$pair: FILTER_FROM ${config[FILTER_FROM]}"
        else
            __report "$counts_name" FAIL "$pair: FILTER_FROM ${config[FILTER_FROM]} is not a readable file"
        fi
    fi

    # The flags themselves are not checked: rclone reports them (D62).
    if (( ${#pair_args[@]} > 0 )); then
        __report "$counts_name" INFO "$pair: ${#pair_args[@]} extra rclone argument(s) ($PAIR_ARG_KEY)"
    fi

    if [[ -z "${config[SYNC_MODE]}" ]]; then
        __report "$counts_name" INFO "$pair: sync mode: none (mount pair)"
        __check_mount_pair_schedule "$counts_name" "$pair"
    else
        __check_sync_pair_keys "$counts_name" "$pair"
        __check_sync_pair_unit "$counts_name" "$pair"
        __check_sync_pair_schedule "$counts_name" config
    fi

    if [[ "$mount_state" == "mounted" ]]; then
        __report "$counts_name" INFO "$pair: mounted at ${config[LOCAL]}"
    elif [[ "$mount_state" == "stale" ]]; then
        __report "$counts_name" WARN "$pair: stale mount at ${config[LOCAL]} (rclone is no longer running; run 'rclonex unmount $pair')"
    fi
}

# Checks one rclonex-*.service file: a mount service, or the service of a
# schedule (its state is the timer's). Sets enabled_name to 1 when a mount
# service is enabled (only those need linger).
# shellcheck disable=SC2034 # enabled_seen_ref writes to the caller's variable
__check_unit() {
    local counts_name="$1"
    local enabled_name="$2"
    local file="$3"
    local manager="$4"
    local -n enabled_seen_ref="$enabled_name"
    local -A state=()
    local pair
    local kind
    local label="service"
    local suffix="service"
    local action="service"
    local exec_path=""
    local detail=""

    pair="$(unit_pair_name "$file")"

    if [[ -L "$file" ]] || ! unit_is_managed "$file"; then
        __report "$counts_name" WARN "${file##*/} is not managed by rclonex (left alone)"

        return 0
    fi

    kind="$(unit_kind "$file")"

    if [[ "$kind" == "schedule" ]]; then
        label="schedule"
        suffix="timer"
        action="schedule"
    fi

    if (( manager )); then
        unit_state "$pair" state "$suffix"
        detail=" (${state[ENABLED]}, ${state[ACTIVE]})"

        if [[ "$kind" == "mount" && "${state[ENABLED]}" == "enabled" ]]; then
            enabled_seen_ref=1
        fi
    fi

    if ! unit_exec_path "$file" exec_path || [[ ! -x "$exec_path" ]]; then
        if [[ "$kind" == "schedule" ]]; then
            __report "$counts_name" FAIL "$pair: schedule runs ${exec_path:-nothing}, which is missing (repo moved? run 'rclonex schedule restart $pair')"
        else
            __report "$counts_name" FAIL "$pair: service runs ${exec_path:-nothing}, which is missing (repo moved? run 'rclonex service enable $pair' again)"
        fi
    else
        __report "$counts_name" OK "$pair: $label$detail"
    fi

    if pair_exists "$pair"; then
        return 0
    fi

    if [[ "$kind" == "schedule" ]]; then
        __report "$counts_name" WARN "$pair: orphan schedule (no pair file; every run fails): run 'rclonex schedule disable $pair'"
    else
        __report "$counts_name" WARN "$pair: orphan $label without a pair file (run 'rclonex $action disable $pair')"
    fi
}

# Checks what schedules need when any exist: systemd 243 or newer (G5),
# systemd-analyze, and notify-send for failure notices (D81).
__check_schedule_tools() {
    local counts_name="$1"
    local version=""

    unit_systemd_version version

    if [[ -n "$version" ]] && (( version < __MIN_SYSTEMD_SCHEDULE )); then
        __report "$counts_name" FAIL "systemd $version is too old for schedules (needs $__MIN_SYSTEMD_SCHEDULE or newer for ExecCondition=)"
    fi

    if ! command -v systemd-analyze > /dev/null 2>&1; then
        __report "$counts_name" WARN "systemd-analyze not found; calendar SCHEDULE values cannot be checked"
    fi

    if ! command -v notify-send > /dev/null 2>&1; then
        __report "$counts_name" INFO "notify-send not found; failed scheduled runs are only in the journal"
    fi
}

# Warns about what the user manager does not share with this shell (D12,
# D18).
__check_manager_env() {
    local counts_name="$1"
    local rclone_bin
    local manager_path=""
    local manager_config=""

    if rclone_bin="$(command -v rclone 2>/dev/null)" && unit_manager_env PATH manager_path \
        && [[ ":$manager_path:" != *":${rclone_bin%/*}:"* ]]; then
        __report "$counts_name" WARN "rclone (${rclone_bin%/*}) is not on the systemd user manager's PATH; services will not find it"
    fi

    if [[ -n "${RCLONE_CONFIG:-}" ]] && unit_manager_env RCLONE_CONFIG manager_config \
        && [[ "$manager_config" != "$RCLONE_CONFIG" ]]; then
        if [[ -z "$manager_config" ]]; then
            manager_config="the default rclone config"
        fi

        __report "$counts_name" WARN "RCLONE_CONFIG differs for the systemd user manager; services use $manager_config"
    fi
}

# Checks the user manager, rclonex units (all, or only the given pair's),
# linger, and the manager's environment.
__check_services() {
    local counts_name="$1"
    local pair="$2"
    local -a files=()
    local enabled_seen=0
    local schedules=0
    local manager=0
    local file
    local linger_level="INFO"

    if [[ -n "$pair" ]]; then
        file="$(unit_path "$pair")"

        if [[ -e "$file" || -L "$file" ]]; then
            files=("$file")
        fi
    else
        unit_list_files files
    fi

    if unit_manager_available; then
        manager=1
        __report "$counts_name" OK "systemd user manager"
    elif (( ${#files[@]} > 0 )); then
        __report "$counts_name" WARN "systemd user manager unreachable; service state checks skipped"
    else
        __report "$counts_name" INFO "systemd user manager unreachable"
    fi

    for file in "${files[@]}"; do
        __check_unit "$counts_name" enabled_seen "$file" "$manager"

        if [[ "$(unit_kind "$file")" == "schedule" ]]; then
            schedules=1
        fi
    done

    if (( schedules )); then
        __check_schedule_tools "$counts_name"
    fi

    if (( ! manager )); then
        __report "$counts_name" SKIP "linger (user manager unreachable)"

        return 0
    fi

    if linger_enabled; then
        __report "$counts_name" OK "linger enabled (services start at boot)"
    else
        if (( enabled_seen )); then
            linger_level="WARN"
        fi

        __report "$counts_name" "$linger_level" "linger is off: services start only at login (to start them at boot: loginctl enable-linger \"\$USER\")"
    fi

    if (( ${#files[@]} > 0 )); then
        __check_manager_env "$counts_name"
    fi
}

# shellcheck disable=SC2034 # arrays are filled and read through namerefs
main() {
    local -A options=()
    local -a args=()
    local -A counts=([OK]=0 [WARN]=0 [FAIL]=0 [SKIP]=0 [INFO]=0)
    local -A state=([RCLONE]=1 [LIST_REPORTED]=0)
    local -a pairs=()
    local pair
    local summary

    __parse_args options args "$@" || return $?

    if (( options[HELP] )); then
        exec bash "$RCLONEX_CMD/help.sh" check
    fi

    __validate_options options args || return $?

    __check_rclone counts || state[RCLONE]=0
    __check_fuse counts
    __check_flock counts
    __check_global counts

    if (( ${#args[@]} == 1 )); then
        pairs=("${args[0]}")
    else
        __check_skipped_files counts
        pair_list pairs
    fi

    if (( ${#pairs[@]} == 0 )); then
        __report counts INFO "no pairs configured (see 'rclonex add')"
    fi

    for pair in "${pairs[@]}"; do
        __check_pair counts state "$pair" "${options[OFFLINE]}"
    done

    __check_services counts "${args[0]:-}"

    summary="${counts[OK]} OK, ${counts[WARN]} WARN, ${counts[FAIL]} FAIL"

    if (( counts[FAIL] > 0 )); then
        log_error "$summary"

        return 1
    fi

    log_info "$summary"
}

main "$@"
