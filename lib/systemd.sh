#!/usr/bin/env bash

if [[ -n "${__RCLONEX_SYSTEMD_LOADED:-}" ]]; then
    return 0
fi

readonly __RCLONEX_SYSTEMD_LOADED=1

# shellcheck source=lib/log.sh
source "$RCLONEX_LIB/log.sh"

readonly __UNIT_MARKER="# Managed by rclonex"

##
# unit_dir
#
# Output:
#   Prints $RCLONEX_UNIT_DIR, else
#   ${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user.
#
unit_dir() {
    if [[ -n "${RCLONEX_UNIT_DIR:-}" ]]; then
        printf '%s\n' "$RCLONEX_UNIT_DIR"

        return 0
    fi

    printf '%s\n' "${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
}

##
# unit_name <pair> [suffix]
#
# Parameters:
#   pair      Pair ID.
#   suffix    service (default) or timer.
#
# Output:
#   Prints rclonex-<pair>.<suffix>.
#
unit_name() {
    local pair="$1"
    local suffix="${2:-service}"

    printf 'rclonex-%s.%s\n' "$pair" "$suffix"
}

##
# unit_path <pair> [suffix]
#
# Parameters:
#   pair      Pair ID.
#   suffix    service (default) or timer.
#
# Output:
#   Prints the full path of the pair's unit file.
#
unit_path() {
    local pair="$1"
    local suffix="${2:-service}"

    printf '%s/rclonex-%s.%s\n' "$(unit_dir)" "$pair" "$suffix"
}

##
# unit_kind <file>
#
# Reads the kind line that follows the marker (D70). Units written before
# kinds existed have none and are mount units.
#
# Parameters:
#   file    Unit file.
#
# Output:
#   Prints mount, schedule, or notify.
#
unit_kind() {
    local file="$1"
    local kind_line=""

    if [[ -f "$file" ]]; then
        { IFS= read -r kind_line && IFS= read -r kind_line; } < "$file" || true
    fi

    case "$kind_line" in
        "# Kind: schedule")
            printf 'schedule\n'
            ;;

        "# Kind: notify")
            printf 'notify\n'
            ;;

        *)
            printf 'mount\n'
            ;;
    esac
}

##
# unit_is_managed <file>
#
# Parameters:
#   file    Unit file to check.
#
# Returns:
#   1 when the file is missing or its first line is not the rclonex marker.
#
unit_is_managed() {
    local file="$1"
    local first_line=""

    [[ -f "$file" ]] || return 1
    IFS= read -r first_line < "$file" || [[ -n "$first_line" ]] || return 1

    [[ "$first_line" == "$__UNIT_MARKER" ]]
}

##
# unit_escape_arg <arg>
#
# Escapes one ExecStart argument: % becomes %%, $ becomes $$, and a value
# containing whitespace, quotes, \ or ; is double-quoted with \ and "
# backslash-escaped.
#
# Parameters:
#   arg    Argument to escape.
#
# Output:
#   Prints the escaped argument.
#
unit_escape_arg() {
    local arg="$1"
    local special='[[:space:]"'\''\\;]'

    arg="${arg//%/%%}"
    arg="${arg//\$/\$\$}"

    if [[ "$arg" =~ $special ]]; then
        arg="${arg//\\/\\\\}"
        arg="${arg//\"/\\\"}"
        arg="\"$arg\""
    fi

    printf '%s\n' "$arg"
}

# Prints the unit file content for a pair and an ExecStart argv.
# shellcheck disable=SC2178 # content_exec_ref is a nameref to the caller's array
__unit_content() {
    local pair="$1"
    local exec_name="$2"
    local -n content_exec_ref="$exec_name"
    local content_arg
    local content_line=""

    for content_arg in "${content_exec_ref[@]}"; do
        content_line+="${content_line:+ }$(unit_escape_arg "$content_arg")"
    done

    printf '%s\n' \
        "$__UNIT_MARKER" \
        "# Kind: mount" \
        "[Unit]" \
        "Description=rclonex mount: $pair" \
        "" \
        "[Service]" \
        "Type=notify" \
        "ExecStart=$content_line" \
        "Restart=on-failure" \
        "RestartSec=10s" \
        "" \
        "[Install]" \
        "WantedBy=default.target"
}

# Writes content to a unit file unless it already holds it: a new file is
# linked into place (atomic, never overwrites), a managed one is replaced.
# Sets changed_name to 1 when the file was written. No daemon-reload.
# Returns 1 (logged) when an unmanaged file is in the way or writing fails.
# shellcheck disable=SC2034 # file_changed_ref writes to the caller's variable
__unit_write_file() {
    local file="$1"
    local content="$2"
    local changed_name="$3"
    local -n file_changed_ref="$changed_name"
    local file_dir="${file%/*}"
    local file_name="${file##*/}"
    local file_tmp
    local file_exists=0

    file_changed_ref=0

    if [[ -e "$file" || -L "$file" ]]; then
        if ! unit_is_managed "$file" || [[ -L "$file" ]]; then
            log_error "$file exists and is not managed by rclonex; not touching it"

            return 1
        fi

        if [[ "$(< "$file")"$'\n' == "$content" ]]; then
            return 0
        fi

        file_exists=1
    fi

    if ! mkdir -p -- "$file_dir"; then
        log_error "Cannot create $file_dir"

        return 1
    fi

    if ! file_tmp="$(mktemp "$file_dir/.$file_name.XXXXXX")"; then
        log_error "Cannot create a temporary file in $file_dir"

        return 1
    fi

    if ! printf '%s' "$content" > "$file_tmp" || ! chmod 0644 -- "$file_tmp"; then
        rm -f -- "$file_tmp"
        log_error "Cannot write $file_tmp"

        return 1
    fi

    if (( file_exists )); then
        if ! mv -f -- "$file_tmp" "$file"; then
            rm -f -- "$file_tmp"
            log_error "Cannot replace $file"

            return 1
        fi
    else
        if ! ln -- "$file_tmp" "$file" 2>/dev/null; then
            rm -f -- "$file_tmp"
            log_error "Cannot create $file (did it appear meanwhile?)"

            return 1
        fi

        rm -f -- "$file_tmp"
    fi

    file_changed_ref=1
}

##
# unit_write <pair> <exec_name> [<changed_name>]
#
# Writes the pair's mount unit and reloads the user manager. A new unit is
# linked into place (atomic, never overwrites); a changed managed unit is
# replaced; an unchanged one is left alone without a reload.
#
# Parameters:
#   pair            Pair ID.
#   exec_name       Name of the indexed array holding the ExecStart argv.
#   changed_name    Optional variable set to 1 when the file was written,
#                   0 otherwise.
#
# Returns:
#   1 when an unmanaged unit is in the way or writing fails (logged).
#
# shellcheck disable=SC2034 # write_changed_ref writes to the caller's variable
unit_write() {
    local pair="$1"
    local exec_name="$2"
    local changed_name="${3:-}"
    local write_dummy=0

    if [[ -z "$changed_name" ]]; then
        changed_name="write_dummy"
    fi

    local -n write_changed_ref="$changed_name"

    __unit_write_file "$(unit_path "$pair")" "$(__unit_content "$pair" "$exec_name")"$'\n' "$changed_name" || return 1

    if (( write_changed_ref )); then
        unit_daemon_reload
    fi
}

# The schedule service of a pair (D70): a oneshot sync, skipped by
# `schedule ready`, with a failure notice.
__unit_schedule_service_content() {
    local pair="$1"
    local rclonex="$2"
    local ac_power="$3"
    local exec

    exec="$(unit_escape_arg "$rclonex")"

    printf '%s\n' "$__UNIT_MARKER" "# Kind: schedule" "[Unit]" "Description=rclonex sync: $pair" \
        "OnFailure=rclonex-notify@%n.service"

    if [[ "$ac_power" == "true" ]]; then
        printf '%s\n' "ConditionACPower=true"
    fi

    printf '%s\n' "" "[Service]" "Type=oneshot" \
        "ExecCondition=$exec schedule ready $pair" \
        "ExecStart=$exec sync $pair -y" \
        "SuccessExitStatus=130 143" \
        "KillMode=mixed"
}

# The timer of a pair's schedule (D70).
__unit_schedule_timer_content() {
    local pair="$1"
    local calendar="$2"
    local random_delay="$3"

    printf '%s\n' "$__UNIT_MARKER" "# Kind: schedule" "[Unit]" "Description=rclonex schedule: $pair" \
        "" "[Timer]" "OnCalendar=$calendar" "Persistent=true"

    if [[ -n "$random_delay" && "$random_delay" != "0" ]]; then
        printf '%s\n' "RandomizedDelaySec=$random_delay"
    fi

    printf '%s\n' "" "[Install]" "WantedBy=timers.target"
}

# The shared failure notice template (D78); %i is the failed unit's name.
__unit_notify_content() {
    local rclonex="$1"

    printf '%s\n' "$__UNIT_MARKER" "# Kind: notify" "[Unit]" "Description=rclonex failure notice: %i" \
        "" "[Service]" "Type=oneshot" "ExecStart=$(unit_escape_arg "$rclonex") schedule notify %i"
}

##
# unit_notify_path
#
# Output:
#   Prints the path of the failure notice template, rclonex-notify@.service.
#
unit_notify_path() {
    printf '%s/rclonex-notify@.service\n' "$(unit_dir)"
}

##
# unit_write_schedule <pair> <rclonex> <calendar> <ac_power> <random_delay> [changed_name]
#
# Writes a pair's schedule service and timer, and the failure notice
# template, each only when its content changed; reloads the user manager
# after any write (D70).
#
# Parameters:
#   pair            Pair ID.
#   rclonex         Absolute path of the rclonex entrypoint.
#   calendar        OnCalendar= expression.
#   ac_power        SCHEDULE_AC_POWER value ("true" adds ConditionACPower).
#   random_delay    SCHEDULE_RANDOM_DELAY value (empty or 0 for none).
#   changed_name    Optional variable set to 1 when the service or the timer
#                   was written, 0 otherwise.
#
# Returns:
#   1 when an unmanaged file is in the way or writing fails (logged).
#
# shellcheck disable=SC2034 # schedule_changed_ref writes to the caller's variable
unit_write_schedule() {
    local pair="$1"
    local rclonex="$2"
    local calendar="$3"
    local ac_power="$4"
    local random_delay="$5"
    local changed_name="${6:-}"
    local schedule_dummy=0
    local service_changed=0
    local timer_changed=0
    local notify_changed=0

    if [[ -z "$changed_name" ]]; then
        changed_name="schedule_dummy"
    fi

    local -n schedule_changed_ref="$changed_name"

    schedule_changed_ref=0
    __unit_write_file "$(unit_path "$pair")" "$(__unit_schedule_service_content "$pair" "$rclonex" "$ac_power")"$'\n' service_changed || return 1
    __unit_write_file "$(unit_path "$pair" timer)" "$(__unit_schedule_timer_content "$pair" "$calendar" "$random_delay")"$'\n' timer_changed || return 1
    __unit_write_file "$(unit_notify_path)" "$(__unit_notify_content "$rclonex")"$'\n' notify_changed || return 1

    if (( service_changed || timer_changed )); then
        schedule_changed_ref=1
    fi

    if (( service_changed || timer_changed || notify_changed )); then
        unit_daemon_reload
    fi
}

##
# unit_schedule_matches <pair> <rclonex> <calendar> <ac_power> <random_delay>
#
# Tells whether a pair's schedule service and timer hold what
# unit_write_schedule would write from these values (check, D81).
#
# Returns:
#   1 when either file is missing or differs.
#
unit_schedule_matches() {
    local pair="$1"
    local rclonex="$2"
    local calendar="$3"
    local ac_power="$4"
    local random_delay="$5"
    local service
    local timer

    service="$(unit_path "$pair")"
    timer="$(unit_path "$pair" timer)"

    [[ -f "$service" && -f "$timer" ]] || return 1
    [[ "$(< "$service")" == "$(__unit_schedule_service_content "$pair" "$rclonex" "$ac_power")" ]] || return 1
    [[ "$(< "$timer")" == "$(__unit_schedule_timer_content "$pair" "$calendar" "$random_delay")" ]]
}

##
# unit_remove <pair> [suffix]
#
# Removes one of the pair's managed unit files and reloads the user manager.
#
# Parameters:
#   pair      Pair ID.
#   suffix    service (default) or timer.
#
# Returns:
#   1 when the unit is not managed by rclonex or cannot be removed (logged).
#
unit_remove() {
    local pair="$1"
    local suffix="${2:-service}"

    __unit_remove_file "$(unit_path "$pair" "$suffix")" || return 1
}

##
# unit_remove_notify
#
# Removes the failure notice template when it exists and is managed.
#
# Returns:
#   1 when it is not managed by rclonex or cannot be removed (logged).
#
unit_remove_notify() {
    __unit_remove_file "$(unit_notify_path)" || return 1
}

# Removes a managed unit file, then reloads; a missing file is fine.
__unit_remove_file() {
    local file="$1"

    if [[ ! -e "$file" && ! -L "$file" ]]; then
        return 0
    fi

    if [[ -L "$file" ]] || ! unit_is_managed "$file"; then
        log_error "$file is not managed by rclonex; not removing it"

        return 1
    fi

    if ! rm -f -- "$file"; then
        log_error "Cannot remove $file"

        return 1
    fi

    unit_daemon_reload
}

##
# unit_daemon_reload
#
# Returns:
#   1 when `systemctl --user daemon-reload` fails (logged).
#
unit_daemon_reload() {
    if ! systemctl --user daemon-reload; then
        log_error "systemctl --user daemon-reload failed"

        return 1
    fi
}

##
# unit_enable_now <pair> [suffix]
#
# Parameters:
#   pair      Pair ID.
#   suffix    service (default) or timer.
#
# Returns:
#   systemctl's status when `enable --now` fails.
#
unit_enable_now() {
    local pair="$1"
    local suffix="${2:-service}"

    systemctl --user enable --now "$(unit_name "$pair" "$suffix")"
}

##
# unit_disable_now <pair> [suffix]
#
# Parameters:
#   pair      Pair ID.
#   suffix    service (default) or timer.
#
# Returns:
#   systemctl's status when `disable --now` fails.
#
unit_disable_now() {
    local pair="$1"
    local suffix="${2:-service}"

    systemctl --user disable --now "$(unit_name "$pair" "$suffix")"
}

##
# unit_restart <pair> [suffix]
#
# Parameters:
#   pair      Pair ID.
#   suffix    service (default) or timer.
#
# Returns:
#   systemctl's status when `restart` fails.
#
unit_restart() {
    local pair="$1"
    local suffix="${2:-service}"

    systemctl --user restart "$(unit_name "$pair" "$suffix")"
}

# Prints one word from `systemctl --user <query> <unit>`, or "-" when empty.
__unit_query() {
    local query="$1"
    local unit="$2"
    local word=""

    word="$(systemctl --user "$query" "$unit" 2>/dev/null)" || true
    word="${word%%$'\n'*}"

    printf '%s\n' "${word:--}"
}

##
# unit_state <pair> <state_name> [suffix]
#
# Fills an associative array with ENABLED (the is-enabled word) and ACTIVE
# (the is-active word). Both are "-" when the pair has no unit file.
#
# Parameters:
#   pair          Pair ID.
#   state_name    Name of the associative array that receives the state.
#   suffix        service (default) or timer.
#
# shellcheck disable=SC2034 # state_ref writes to the caller's array
unit_state() {
    local pair="$1"
    local state_name="$2"
    local suffix="${3:-service}"
    local -n state_ref="$state_name"
    local state_file
    local state_unit

    state_ref=([ENABLED]="-" [ACTIVE]="-")
    state_file="$(unit_path "$pair" "$suffix")"

    if [[ ! -e "$state_file" ]]; then
        return 0
    fi

    state_unit="$(unit_name "$pair" "$suffix")"
    state_ref[ENABLED]="$(__unit_query is-enabled "$state_unit")"
    state_ref[ACTIVE]="$(__unit_query is-active "$state_unit")"
}

##
# unit_is_active <pair> [suffix]
#
# Parameters:
#   pair      Pair ID.
#   suffix    service (default) or timer.
#
# Returns:
#   1 unless is-active prints active, activating, or reloading.
#
unit_is_active() {
    local pair="$1"
    local suffix="${2:-service}"
    local state

    state="$(__unit_query is-active "$(unit_name "$pair" "$suffix")")"

    [[ "$state" == "active" || "$state" == "activating" || "$state" == "reloading" ]]
}

##
# unit_mount_active <pair>
#
# Tells whether the pair's mount service is running: its unit is a mount
# unit and is active. A schedule service is active only while a scheduled
# sync runs, so it never counts (G3).
#
# Parameters:
#   pair    Pair ID.
#
# Returns:
#   1 when the pair has no mount unit or it is not active.
#
unit_mount_active() {
    local pair="$1"
    local file

    file="$(unit_path "$pair")"

    [[ -f "$file" ]] || return 1
    [[ "$(unit_kind "$file")" == "mount" ]] || return 1

    unit_is_active "$pair"
}

##
# unit_is_self <pair>
#
# Checks whether this process runs inside the pair's own unit (D11): a line
# of ${RCLONEX_CGROUP_FILE:-/proc/self/cgroup} ends with
# /rclonex-<pair>.service.
#
# Parameters:
#   pair    Pair ID.
#
# Returns:
#   1 when it does not, or the file cannot be read.
#
unit_is_self() {
    local pair="$1"
    local file="${RCLONEX_CGROUP_FILE:-/proc/self/cgroup}"
    local suffix
    local line

    suffix="/$(unit_name "$pair")"

    [[ -r "$file" ]] || return 1

    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ "$line" == *"$suffix" ]]; then
            return 0
        fi
    done < "$file"

    return 1
}

##
# unit_list_files <files_name> [kind]
#
# Lists the pairs' unit files. Names with "@" (templates such as
# rclonex-notify@.service) are skipped: pair IDs never contain one.
#
# Parameters:
#   files_name    Name of the indexed array that receives the sorted paths.
#   kind          Optional: mount (the rclonex-*.service files of that kind)
#                 or schedule (the rclonex-*.timer files of that kind).
#                 Without it, every rclonex-*.service.
#
# shellcheck disable=SC2034 # list_files_ref writes to the caller's array
unit_list_files() {
    local files_name="$1"
    local kind="${2:-}"
    local -n list_files_ref="$files_name"
    local list_dir
    local list_file
    local list_suffix="service"

    list_files_ref=()
    list_dir="$(unit_dir)"

    if [[ "$kind" == "schedule" ]]; then
        list_suffix="timer"
    fi

    for list_file in "$list_dir"/rclonex-*."$list_suffix"; do
        if [[ ! -e "$list_file" && ! -L "$list_file" ]] || [[ "${list_file##*/}" == *@* ]]; then
            continue
        fi

        if [[ -n "$kind" && "$(unit_kind "$list_file")" != "$kind" ]]; then
            continue
        fi

        list_files_ref+=("$list_file")
    done
}

##
# unit_pair_name <file>
#
# Parameters:
#   file    Unit file path.
#
# Output:
#   Prints the pair ID from rclonex-<pair>.service or rclonex-<pair>.timer.
#
unit_pair_name() {
    local file="$1"
    local name="${file##*/}"

    name="${name#rclonex-}"
    name="${name%.service}"
    printf '%s\n' "${name%.timer}"
}

##
# unit_exec_path <file> <result_name>
#
# Reads the executable of the first ExecStart= line, undoing the quoting and
# the %%/$$ escapes written by unit_write.
#
# Parameters:
#   file           Unit file.
#   result_name    Name of the variable that receives the executable path.
#
# Returns:
#   1 when the file has no ExecStart= line.
#
# shellcheck disable=SC2034 # exec_path_ref writes to the caller's variable
unit_exec_path() {
    local file="$1"
    local result_name="$2"
    local -n exec_path_ref="$result_name"
    local exec_line=""
    local exec_value=""
    local exec_char
    local exec_index

    while IFS= read -r exec_line || [[ -n "$exec_line" ]]; do
        if [[ "$exec_line" == ExecStart=* ]]; then
            exec_value="${exec_line#ExecStart=}"
            break
        fi

        exec_line=""
    done < "$file"

    [[ -n "$exec_line" ]] || return 1

    if [[ "$exec_value" == \"* ]]; then
        exec_line=""

        for (( exec_index = 1; exec_index < ${#exec_value}; exec_index++ )); do
            exec_char="${exec_value:exec_index:1}"

            if [[ "$exec_char" == "\\" ]]; then
                exec_index=$(( exec_index + 1 ))
                exec_line+="${exec_value:exec_index:1}"
            elif [[ "$exec_char" == "\"" ]]; then
                break
            else
                exec_line+="$exec_char"
            fi
        done

        exec_value="$exec_line"
    else
        exec_value="${exec_value%%[[:space:]]*}"
    fi

    exec_value="${exec_value//%%/%}"
    exec_path_ref="${exec_value//\$\$/\$}"
}

##
# unit_timer_info <pair> <info_name>
#
# Reads a schedule's run times and result (D82). Sets NEXT and LAST (the
# timer's NextElapseUSecRealtime and LastTriggerUSec, as systemd prints
# them) and RESULT ("running" while the service is activating, else its
# Result). Each is "-" when empty or the manager cannot be asked.
#
# Parameters:
#   pair         Pair ID.
#   info_name    Name of the associative array that receives the keys.
#
# shellcheck disable=SC2034 # timer_info_ref writes to the caller's array
unit_timer_info() {
    local pair="$1"
    local info_name="$2"
    local -n timer_info_ref="$info_name"
    local line
    local key
    local value
    local service_active=""
    local service_result=""

    timer_info_ref=([NEXT]="-" [LAST]="-" [RESULT]="-")

    while IFS= read -r line; do
        key="${line%%=*}"
        value="${line#*=}"

        case "$key" in
            NextElapseUSecRealtime)
                timer_info_ref[NEXT]="${value:--}"
                ;;

            LastTriggerUSec)
                timer_info_ref[LAST]="${value:--}"
                ;;
        esac
    done < <(systemctl --user show "$(unit_name "$pair" timer)" -p NextElapseUSecRealtime -p LastTriggerUSec 2>/dev/null || true)

    while IFS= read -r line; do
        key="${line%%=*}"
        value="${line#*=}"

        case "$key" in
            ActiveState)
                service_active="$value"
                ;;

            Result)
                service_result="$value"
                ;;
        esac
    done < <(systemctl --user show "$(unit_name "$pair")" -p ActiveState -p Result 2>/dev/null || true)

    if [[ "$service_active" == "activating" ]]; then
        timer_info_ref[RESULT]="running"
    elif [[ "${timer_info_ref[LAST]}" != "-" && -n "$service_result" ]]; then
        timer_info_ref[RESULT]="$service_result"
    fi
}

##
# unit_systemd_version <result_name>
#
# Reads systemd's version number from `systemctl --version` ("systemd 255
# (...)").
#
# Parameters:
#   result_name    Name of the variable that receives the number (empty
#                  when it cannot be read).
#
# shellcheck disable=SC2034 # version_ref writes to the caller's variable
unit_systemd_version() {
    local result_name="$1"
    local -n version_ref="$result_name"
    local first_line=""

    version_ref=""
    first_line="$(systemctl --version 2>/dev/null | head -n 1)" || true

    if [[ "$first_line" =~ ^systemd\ ([0-9]+) ]]; then
        version_ref="${BASH_REMATCH[1]}"
    fi
}

##
# unit_manager_available
#
# Returns:
#   1 when the systemd user manager cannot be reached.
#
unit_manager_available() {
    systemctl --user show-environment > /dev/null 2>&1
}

##
# unit_warn_manager_env
#
# Warns about settings the user manager does not share with this shell
# (D12, D18): rclone's directory missing from the manager's PATH, and an
# RCLONE_CONFIG the manager does not have. Used after writing a unit.
#
unit_warn_manager_env() {
    local rclone_bin
    local rclone_dir
    local manager_path=""
    local manager_config=""

    if rclone_bin="$(command -v rclone 2>/dev/null)"; then
        rclone_dir="${rclone_bin%/*}"

        if unit_manager_env PATH manager_path && [[ ":$manager_path:" != *":$rclone_dir:"* ]]; then
            log_warn "rclone is in $rclone_dir, which is not on the systemd user manager's PATH; the service will not find it"
            log_warn "Add it to PATH in ~/.config/environment.d/*.conf, or install rclone in /usr/bin"
        fi
    fi

    if [[ -n "${RCLONE_CONFIG:-}" ]] && unit_manager_env RCLONE_CONFIG manager_config \
        && [[ "$manager_config" != "$RCLONE_CONFIG" ]]; then
        log_warn "RCLONE_CONFIG is set in this shell but not for the systemd user manager; the service uses rclone's default config"
        log_warn "Set RCLONE_CONFIG=$RCLONE_CONFIG in ~/.config/environment.d/rclone.conf, then log in again"
    fi
}

##
# unit_require_manager
#
# Logs an error when the systemd user manager cannot be reached.
#
# Returns:
#   1 when the manager cannot be reached.
#
unit_require_manager() {
    if ! unit_manager_available; then
        log_error "Cannot reach the systemd user manager (systemctl --user); log in to a session, or enable linger for SSH use"

        return 1
    fi
}

##
# unit_journal_hint <pair>
#
# Logs where to read the journal of a pair's unit.
#
# Parameters:
#   pair    Pair ID.
#
unit_journal_hint() {
    local pair="$1"

    log_info "[$pair] see 'rclonex log $pair --last' for details"
}

##
# unit_last_invocation <pair> <result_name>
#
# Finds the invocation ID of the latest run of rclonex-<pair>.service in
# the journal (D88): the newest of its last 20 entries that has one. The
# unit's own processes log it as _SYSTEMD_INVOCATION_ID, the manager's
# Starting/Finished lines as USER_INVOCATION_ID; the latter wins in an
# entry that has both (there the former is the manager's own).
#
# Parameters:
#   pair           Pair ID.
#   result_name    Name of the variable that receives the 32-digit hex ID.
#
# Returns:
#   1 when journalctl fails.
#   2 when the unit has no journal entries.
#   3 when none of its last 20 entries has an invocation ID.
#
# shellcheck disable=SC2034 # invocation_ref writes to the caller's variable
unit_last_invocation() {
    local pair="$1"
    local result_name="$2"
    local -n invocation_ref="$result_name"
    local export_output
    local line
    local found=""
    local entry_process=""
    local entry_manager=""
    local entries=0
    local in_entry=0

    export_output="$(journalctl --user -u "$(unit_name "$pair")" -n 20 -o export \
        --output-fields=_SYSTEMD_INVOCATION_ID,USER_INVOCATION_ID --no-pager 2>/dev/null)" \
        || return 1

    # Entries are oldest first, separated by blank lines; a trailing blank
    # line closes the last one.
    while IFS= read -r line; do
        if [[ -z "$line" ]]; then
            if (( in_entry )) && [[ -n "${entry_manager:-$entry_process}" ]]; then
                found="${entry_manager:-$entry_process}"
            fi

            in_entry=0
            entry_process=""
            entry_manager=""
            continue
        fi

        if (( ! in_entry )); then
            in_entry=1
            entries=$(( entries + 1 ))
        fi

        if [[ "$line" =~ ^_SYSTEMD_INVOCATION_ID=([0-9a-f]{32})$ ]]; then
            entry_process="${BASH_REMATCH[1]}"
        elif [[ "$line" =~ ^USER_INVOCATION_ID=([0-9a-f]{32})$ ]]; then
            entry_manager="${BASH_REMATCH[1]}"
        fi
    done <<< "$export_output"$'\n'

    if (( entries == 0 )); then
        return 2
    fi

    if [[ -z "$found" ]]; then
        return 3
    fi

    invocation_ref="$found"
}

##
# unit_manager_env <name> <result_name>
#
# Reads one variable from the user manager's environment.
#
# Parameters:
#   name           Variable name, such as PATH.
#   result_name    Name of the variable that receives the value (empty when
#                  unset).
#
# Returns:
#   1 when the manager cannot be reached.
#
# shellcheck disable=SC2034 # env_ref writes to the caller's variable
unit_manager_env() {
    local name="$1"
    local result_name="$2"
    local -n env_ref="$result_name"
    local env_output
    local env_line

    env_output="$(systemctl --user show-environment 2>/dev/null)" || return 1
    env_ref=""

    while IFS= read -r env_line; do
        if [[ "$env_line" == "$name="* ]]; then
            env_ref="${env_line#"$name="}"

            return 0
        fi
    done <<< "$env_output"
}

##
# linger_enabled
#
# Returns:
#   1 unless loginctl reports Linger=yes for the current user.
#
linger_enabled() {
    local user="${USER:-}"
    local value

    if [[ -z "$user" ]]; then
        user="$(id -un)"
    fi

    value="$(loginctl show-user "$user" --property=Linger --value 2>/dev/null)" || return 1

    [[ "$value" == "yes" ]]
}
