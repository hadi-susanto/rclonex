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

##
# unit_write <pair> <exec_name> [<changed_name>]
#
# Writes the pair's unit and reloads the user manager. A new unit is linked
# into place (atomic, never overwrites); a changed managed unit is replaced;
# an unchanged one is left alone without a reload.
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
    local write_file
    local write_dir
    local write_tmp
    local write_content
    local write_exists=0

    if [[ -z "$changed_name" ]]; then
        changed_name="write_dummy"
    fi

    local -n write_changed_ref="$changed_name"

    write_changed_ref=0
    write_file="$(unit_path "$pair")"
    write_dir="${write_file%/*}"
    write_content="$(__unit_content "$pair" "$exec_name")"$'\n'

    if [[ -e "$write_file" || -L "$write_file" ]]; then
        if ! unit_is_managed "$write_file" || [[ -L "$write_file" ]]; then
            log_error "$write_file exists and is not managed by rclonex; not touching it"

            return 1
        fi

        if [[ "$(< "$write_file")"$'\n' == "$write_content" ]]; then
            return 0
        fi

        write_exists=1
    fi

    if ! mkdir -p -- "$write_dir"; then
        log_error "Cannot create $write_dir"

        return 1
    fi

    if ! write_tmp="$(mktemp "$write_dir/.rclonex-$pair.service.XXXXXX")"; then
        log_error "Cannot create a temporary file in $write_dir"

        return 1
    fi

    if ! printf '%s' "$write_content" > "$write_tmp" || ! chmod 0644 -- "$write_tmp"; then
        rm -f -- "$write_tmp"
        log_error "Cannot write $write_tmp"

        return 1
    fi

    if (( write_exists )); then
        if ! mv -f -- "$write_tmp" "$write_file"; then
            rm -f -- "$write_tmp"
            log_error "Cannot replace $write_file"

            return 1
        fi
    else
        if ! ln -- "$write_tmp" "$write_file" 2>/dev/null; then
            rm -f -- "$write_tmp"
            log_error "Cannot create $write_file (did it appear meanwhile?)"

            return 1
        fi

        rm -f -- "$write_tmp"
    fi

    write_changed_ref=1
    unit_daemon_reload
}

##
# unit_remove <pair>
#
# Removes the pair's managed unit file and reloads the user manager.
#
# Parameters:
#   pair    Pair ID.
#
# Returns:
#   1 when the unit is not managed by rclonex or cannot be removed (logged).
#
unit_remove() {
    local pair="$1"
    local file

    file="$(unit_path "$pair")"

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
# unit_enable_now <pair>
#
# Returns:
#   systemctl's status when `enable --now` fails.
#
unit_enable_now() {
    local pair="$1"

    systemctl --user enable --now "$(unit_name "$pair")"
}

##
# unit_disable_now <pair>
#
# Returns:
#   systemctl's status when `disable --now` fails.
#
unit_disable_now() {
    local pair="$1"

    systemctl --user disable --now "$(unit_name "$pair")"
}

##
# unit_restart <pair>
#
# Returns:
#   systemctl's status when `restart` fails.
#
unit_restart() {
    local pair="$1"

    systemctl --user restart "$(unit_name "$pair")"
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
# unit_state <pair> <state_name>
#
# Fills an associative array with ENABLED (the is-enabled word) and ACTIVE
# (the is-active word). Both are "-" when the pair has no unit file.
#
# Parameters:
#   pair          Pair ID.
#   state_name    Name of the associative array that receives the state.
#
# shellcheck disable=SC2034 # state_ref writes to the caller's array
unit_state() {
    local pair="$1"
    local state_name="$2"
    local -n state_ref="$state_name"
    local state_file
    local state_unit

    state_ref=([ENABLED]="-" [ACTIVE]="-")
    state_file="$(unit_path "$pair")"

    if [[ ! -e "$state_file" ]]; then
        return 0
    fi

    state_unit="$(unit_name "$pair")"
    state_ref[ENABLED]="$(__unit_query is-enabled "$state_unit")"
    state_ref[ACTIVE]="$(__unit_query is-active "$state_unit")"
}

##
# unit_is_active <pair>
#
# Parameters:
#   pair    Pair ID.
#
# Returns:
#   1 unless is-active prints active, activating, or reloading.
#
unit_is_active() {
    local pair="$1"
    local state

    state="$(__unit_query is-active "$(unit_name "$pair")")"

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
#   kind          Optional: mount (rclonex-*.service of that kind) or
#                 schedule (the rclonex-*.timer files). Without it, every
#                 rclonex-*.service.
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

        if [[ "$kind" == "mount" && "$(unit_kind "$list_file")" != "mount" ]]; then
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

    log_info "[$pair] see 'journalctl --user -u $(unit_name "$pair")' for details"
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
