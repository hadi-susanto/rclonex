#!/usr/bin/env bash

if [[ -n "${__RCLONEX_PAIRS_LOADED:-}" ]]; then
    return 0
fi

readonly __RCLONEX_PAIRS_LOADED=1

# shellcheck source=lib/log.sh
source "$RCLONEX_LIB/log.sh"

readonly __PAIR_ID_PATTERN='^[A-Za-z0-9][A-Za-z0-9_-]*$'

# Every key a pair file may hold, in the order pair_write writes them.
declare -gra PAIR_KEYS=(
    REMOTE
    LOCAL
    SYNC_MODE
    FILTER_FROM
    SCHEDULE
    SCHEDULE_AC_POWER
    SCHEDULE_RANDOM_DELAY
    MOUNT_VOL_NAME
    MOUNT_CACHE_MODE
    MOUNT_CACHE_DIR
    MOUNT_CACHE_MAX_SIZE
    MOUNT_CACHE_MAX_AGE
)

# Keys rclonex.conf may set as defaults for every pair.
# shellcheck disable=SC2034 # passed by name to __pair_parse_file
declare -gra PAIR_GLOBAL_KEYS=(
    FILTER_FROM
    SCHEDULE_AC_POWER
    SCHEDULE_RANDOM_DELAY
    MOUNT_CACHE_MODE
    MOUNT_CACHE_DIR
    MOUNT_CACHE_MAX_SIZE
    MOUNT_CACHE_MAX_AGE
)

# Pair keys that only apply to mount pairs (D13); a sync pair ignores them.
# shellcheck disable=SC2034 # used by add and edit
declare -gra PAIR_MOUNT_KEYS=(
    MOUNT_VOL_NAME
    MOUNT_CACHE_MODE
    MOUNT_CACHE_DIR
    MOUNT_CACHE_MAX_SIZE
    MOUNT_CACHE_MAX_AGE
)

# Pair keys that only apply to sync pairs: when `rclonex schedule` runs the
# pair (D71, D72). A mount pair ignores them; rclonex.conf may set
# SCHEDULE_AC_POWER and SCHEDULE_RANDOM_DELAY as defaults, never SCHEDULE.
# shellcheck disable=SC2034 # used by add, edit, check, and schedule
declare -gra PAIR_SCHEDULE_KEYS=(
    SCHEDULE
    SCHEDULE_AC_POWER
    SCHEDULE_RANDOM_DELAY
)

# The only key that may repeat: each line is one extra rclone argument,
# kept apart from PAIR_KEYS so loops over the scalar keys never see it (D57).
readonly PAIR_ARG_KEY=RCLONE_ARG

# Keys holding paths: a leading ~/ or $HOME/ is expanded to $HOME/.
declare -gra __PAIR_PATH_KEYS=(LOCAL FILTER_FROM MOUNT_CACHE_DIR)

# Every SYNC_MODE value, in the order help and prompts list them.
declare -gra PAIR_SYNC_MODES=(push pull bisync copy-push copy-pull move-push move-pull)

##
# pair_config_dir
#
# Output:
#   Prints $RCLONEX_CONFIG_DIR, else ${XDG_CONFIG_HOME:-$HOME/.config}/rclonex.
#
pair_config_dir() {
    if [[ -n "${RCLONEX_CONFIG_DIR:-}" ]]; then
        printf '%s\n' "$RCLONEX_CONFIG_DIR"

        return 0
    fi

    printf '%s\n' "${XDG_CONFIG_HOME:-$HOME/.config}/rclonex"
}

##
# pair_valid_id <pair>
#
# Checks a pair ID against ^[A-Za-z0-9][A-Za-z0-9_-]*$.
#
# Parameters:
#   pair    Pair ID to check.
#
# Returns:
#   1 when the ID is invalid.
#
pair_valid_id() {
    local pair="$1"

    [[ "$pair" =~ $__PAIR_ID_PATTERN ]]
}

##
# pair_file <pair>
#
# Builds the configuration file path of a pair.
#
# Parameters:
#   pair    Pair ID.
#
# Output:
#   Prints <config_dir>/pairs.d/<pair>.conf.
#
# Returns:
#   1 when the pair ID is invalid.
#
pair_file() {
    local pair="$1"
    local config_dir

    pair_valid_id "$pair" || return 1

    config_dir="$(pair_config_dir)"
    printf '%s\n' "$config_dir/pairs.d/$pair.conf"
}

##
# pair_exists <pair>
#
# Checks that a pair has a loadable file: a valid ID and a regular file that
# is not a symlink.
#
# Parameters:
#   pair    Pair ID.
#
# Returns:
#   1 when the pair does not exist or is not loadable.
#
pair_exists() {
    local pair="$1"
    local file

    file="$(pair_file "$pair")" || return 1

    [[ -f "$file" && ! -L "$file" ]]
}

##
# pair_list <pairs_name>
#
# Lists the IDs of loadable pair files in pairs.d, sorted: *.conf regular
# files that are not symlinks and have a valid ID. Other files are skipped
# silently.
#
# Parameters:
#   pairs_name    Name of the indexed array that receives the IDs.
#
# shellcheck disable=SC2034 # pairs_ref writes to the caller's array
pair_list() {
    local pairs_name="$1"
    local -n pairs_ref="$pairs_name"
    local list_dir
    local list_file
    local list_id

    pairs_ref=()
    list_dir="$(pair_config_dir)/pairs.d"

    if [[ ! -d "$list_dir" ]]; then
        return 0
    fi

    for list_file in "$list_dir"/*.conf; do
        list_id="${list_file##*/}"
        list_id="${list_id%.conf}"

        if [[ -f "$list_file" && ! -L "$list_file" ]] && pair_valid_id "$list_id"; then
            pairs_ref+=("$list_id")
        fi
    done
}

##
# pair_skipped_files <files_name>
#
# Lists the *.conf entries in pairs.d (dotfiles included) that pair_list
# ignores: symlinks, dotfiles, invalid IDs, and entries that are not regular
# files. Other suffixes are not listed, because renaming disables a pair.
#
# Parameters:
#   files_name    Name of the indexed array that receives the full paths.
#
# shellcheck disable=SC2034 # skipped_ref writes to the caller's array
pair_skipped_files() {
    local files_name="$1"
    local -n skipped_ref="$files_name"
    local skipped_dir
    local skipped_file
    local skipped_id

    skipped_ref=()
    skipped_dir="$(pair_config_dir)/pairs.d"

    if [[ ! -d "$skipped_dir" ]]; then
        return 0
    fi

    for skipped_file in "$skipped_dir"/.*.conf "$skipped_dir"/*.conf; do
        if [[ ! -e "$skipped_file" && ! -L "$skipped_file" ]]; then
            continue
        fi

        skipped_id="${skipped_file##*/}"
        skipped_id="${skipped_id%.conf}"

        if [[ -f "$skipped_file" && ! -L "$skipped_file" ]] && pair_valid_id "$skipped_id"; then
            continue
        fi

        skipped_ref+=("$skipped_file")
    done
}

##
# pair_global_file
#
# Output:
#   Prints the path of rclonex.conf in the config directory.
#
pair_global_file() {
    printf '%s\n' "$(pair_config_dir)/rclonex.conf"
}

##
# pair_global_template
#
# Output:
#   Prints the commented content a new rclonex.conf starts from: every
#   global key, commented out, with its built-in default.
#
pair_global_template() {
    cat <<'EOF'
# rclonex global defaults: every pair uses these unless its own file sets
# the key. Uncomment a line to change a default; the values shown are the
# built-in defaults.
#
#FILTER_FROM="/path/to/filter-rules.txt"
#
# Scheduled syncs (rclonex schedule); after a change, run
# 'rclonex schedule restart <pair>' for each schedule.
#SCHEDULE_AC_POWER="false"
#SCHEDULE_RANDOM_DELAY="5m"
#
#MOUNT_CACHE_MODE="writes"
#MOUNT_CACHE_DIR="~/.cache/rclone"
#MOUNT_CACHE_MAX_SIZE="1G"
#MOUNT_CACHE_MAX_AGE="720h"
EOF
}

##
# pair_global_create
#
# Creates rclonex.conf from pair_global_template when it does not exist yet.
# Every line of the template is commented, so the new file changes no
# default. The file is written to a temporary file and linked into place, so
# an existing file is never overwritten.
#
# Returns:
#   1 when the file cannot be created (logged). An existing file is success.
#
pair_global_create() {
    local create_file
    local create_dir
    local create_tmp

    create_file="$(pair_global_file)"
    create_dir="${create_file%/*}"

    if [[ -e "$create_file" || -L "$create_file" ]]; then
        return 0
    fi

    if ! mkdir -p -- "$create_dir"; then
        log_error "Cannot create $create_dir"

        return 1
    fi

    if ! create_tmp="$(mktemp "$create_dir/.rclonex.conf.XXXXXX")"; then
        log_error "Cannot create a temporary file in $create_dir"

        return 1
    fi

    if ! pair_global_template > "$create_tmp"; then
        rm -f -- "$create_tmp"
        log_error "Cannot write $create_tmp"

        return 1
    fi

    # Losing a race to another writer is fine: the file exists either way.
    if ! ln -- "$create_tmp" "$create_file" 2>/dev/null && [[ ! -e "$create_file" ]]; then
        rm -f -- "$create_tmp"
        log_error "Cannot create $create_file"

        return 1
    fi

    rm -f -- "$create_tmp"
}

##
# pair_global_valid [file]
#
# Parses rclonex.conf (or another file holding global defaults) and validates
# its values, with paths expanded. A missing file is valid.
#
# Parameters:
#   file    File to check; defaults to pair_global_file.
#
# Returns:
#   1 when the file is unreadable or invalid; every error is logged.
#
pair_global_valid() {
    local -A global_values=()
    local global_file="${1:-}"
    local global_key
    local global_value
    local global_failed=0

    if [[ -z "$global_file" ]]; then
        global_file="$(pair_global_file)"
    fi

    if [[ ! -e "$global_file" ]]; then
        return 0
    fi

    __pair_parse_file "$global_file" global_values PAIR_GLOBAL_KEYS || return 1

    for global_key in "${!global_values[@]}"; do
        global_value="${global_values[$global_key]}"

        if [[ " ${__PAIR_PATH_KEYS[*]} " == *" $global_key "* ]]; then
            global_value="$(pair_expand_path "$global_value")"
        fi

        pair_validate_value "$global_key" "$global_value" "$global_file" || global_failed=1
    done

    if (( global_failed )); then
        return 1
    fi
}

##
# pair_read_values <file> <values_name> <keys_name> [args_name]
#
# Parses a pair file or rclonex.conf as written: no defaults merged, no
# paths expanded, nothing validated beyond the file format.
#
# Parameters:
#   file           File to read.
#   values_name    Name of the associative array that receives the values.
#   keys_name      Name of the indexed array of allowed keys (PAIR_KEYS or
#                  PAIR_GLOBAL_KEYS).
#   args_name      Optional name of the indexed array that receives the
#                  RCLONE_ARG values. Pass it for a pair file; without it an
#                  RCLONE_ARG line is an error (rclonex.conf, D59).
#
# Returns:
#   1 when the file is unreadable or malformed (errors are logged as
#   file:line).
#
pair_read_values() {
    local file="$1"
    local values_name="$2"
    local keys_name="$3"
    local args_name="${4:-}"

    __pair_parse_file "$file" "$values_name" "$keys_name" "$args_name"
}

##
# pair_builtin_defaults <values_name>
#
# Fills the built-in value of every pair key, without rclonex.conf.
#
# Parameters:
#   values_name    Name of the associative array that receives the values
#                  (empty for keys without a default).
#
# shellcheck disable=SC2034 # builtin_values_ref writes to the caller's array
pair_builtin_defaults() {
    local values_name="$1"
    local -n builtin_values_ref="$values_name"
    local builtin_key

    builtin_values_ref=()

    for builtin_key in "${PAIR_KEYS[@]}"; do
        builtin_values_ref["$builtin_key"]=""
    done

    builtin_values_ref[MOUNT_CACHE_MODE]="writes"
    builtin_values_ref[MOUNT_CACHE_DIR]="$HOME/.cache/rclone"
    builtin_values_ref[MOUNT_CACHE_MAX_SIZE]="1G"
    builtin_values_ref[MOUNT_CACHE_MAX_AGE]="720h"
}

##
# pair_defaults <values_name> <sources_name>
#
# Fills the value every pair key falls back to when a pair file leaves it
# unset: the built-in default, overridden by rclonex.conf. Values are as
# written (paths not expanded).
#
# Parameters:
#   values_name     Name of the associative array that receives the values
#                   (empty for keys without a default).
#   sources_name    Name of the associative array that receives, per key,
#                   "built-in" or the rclonex.conf path.
#
# Returns:
#   1 when rclonex.conf exists but does not parse (errors are logged).
#
# shellcheck disable=SC2034 # defaults_*_ref write to the caller's arrays
pair_defaults() {
    local values_name="$1"
    local sources_name="$2"
    local -n defaults_values_ref="$values_name"
    local -n defaults_sources_ref="$sources_name"
    local -A defaults_global=()
    local defaults_file
    local defaults_key

    pair_builtin_defaults "$values_name"
    defaults_sources_ref=()

    for defaults_key in "${PAIR_KEYS[@]}"; do
        defaults_sources_ref["$defaults_key"]="built-in"
    done

    defaults_file="$(pair_global_file)"

    if [[ ! -f "$defaults_file" ]]; then
        return 0
    fi

    __pair_parse_file "$defaults_file" defaults_global PAIR_GLOBAL_KEYS || return 1

    for defaults_key in "${!defaults_global[@]}"; do
        defaults_values_ref["$defaults_key"]="${defaults_global[$defaults_key]}"
        defaults_sources_ref["$defaults_key"]="$defaults_file"
    done
}

##
# pair_file_keys <pair> <keys_name>
#
# Lists the keys a pair file sets itself, without rclonex.conf defaults.
#
# Parameters:
#   pair         Pair ID.
#   keys_name    Name of the indexed array that receives the keys, in
#                PAIR_KEYS order.
#
# Returns:
#   1 when the pair ID is invalid or the file does not parse (errors are
#   logged).
#
# shellcheck disable=SC2034 # keys_ref writes to the caller's array
pair_file_keys() {
    local pair="$1"
    local keys_name="$2"
    local -n keys_ref="$keys_name"
    local -A keys_values=()
    local -a keys_args=()
    local keys_file
    local keys_key

    keys_ref=()
    keys_file="$(pair_file "$pair")" || return 1
    __pair_parse_file "$keys_file" keys_values PAIR_KEYS keys_args || return 1

    for keys_key in "${PAIR_KEYS[@]}"; do
        if [[ -n "${keys_values[$keys_key]+set}" ]]; then
            keys_ref+=("$keys_key")
        fi
    done
}

##
# pair_expand_path <value>
#
# Expands a leading ~/ or $HOME/ to $HOME/. Nothing else is expanded.
#
# Parameters:
#   value    Path value as written in a file or given by the user.
#
# Output:
#   Prints the expanded value.
#
pair_expand_path() {
    local value="$1"

    # shellcheck disable=SC2088 # a literal ~/ prefix is matched on purpose
    case "$value" in
        "~/"*)
            value="$HOME/${value#"~/"}"
            ;;

        "\$HOME/"*)
            value="$HOME/${value#"\$HOME/"}"
            ;;
    esac

    printf '%s\n' "$value"
}

##
# pair_validate_input <key> <value>
#
# Validates a value as the user types it (an option, a prompt answer, or
# --set): an empty value means "unset" and is valid except for the required
# REMOTE and LOCAL; path values are expanded before they are checked. Logs
# the reason when the value is invalid.
#
# Parameters:
#   key      Pair key.
#   value    Value as typed.
#
# Returns:
#   1 when the value is invalid or a required value is empty.
#
pair_validate_input() {
    local key="$1"
    local value="$2"

    if [[ -z "$value" ]]; then
        if [[ "$key" == "REMOTE" || "$key" == "LOCAL" ]]; then
            log_error "$key is required"

            return 1
        fi

        return 0
    fi

    if [[ " ${__PAIR_PATH_KEYS[*]} " == *" $key "* ]]; then
        value="$(pair_expand_path "$value")"
    fi

    pair_validate_value "$key" "$value"
}

##
# pair_key_prompt <key> [fallback] [origin]
#
# Builds the question for one key, saying what an empty answer falls back to.
#
# Parameters:
#   key         Pair key.
#   fallback    Value used when the key is unset (from pair_defaults).
#   origin      Where the fallback comes from: "built-in" or a file path.
#
# Output:
#   Prints the question, for example
#   "Cache directory (empty = /home/u/.cache/rclone, built-in)".
#
pair_key_prompt() {
    local key="$1"
    local fallback="${2:-}"
    local origin="${3:-built-in}"
    local label
    local empty="empty"

    if [[ "$origin" != "built-in" ]]; then
        origin="${origin##*/}"
    fi

    case "$key" in
        REMOTE)
            printf '%s\n' "Remote (name:path, e.g. onedrive:Documents)"

            return 0
            ;;

        LOCAL)
            printf '%s\n' "Local directory (absolute, ~/ allowed)"

            return 0
            ;;

        SYNC_MODE)
            printf '%s\n' "Sync mode (used by 'rclonex sync'; none = mount pair)"

            return 0
            ;;

        FILTER_FROM)
            label="Filter file (--filter-from)"
            ;;

        SCHEDULE)
            label="Schedule, e.g. 15m, 1h, 1d, 02:30, Mon..Fri 09:00"
            ;;

        SCHEDULE_AC_POWER)
            if [[ -z "$fallback" ]]; then
                printf '%s\n' "Only on AC power (true or false; empty = false)"

                return 0
            fi

            label="Only on AC power (true or false)"
            ;;

        SCHEDULE_RANDOM_DELAY)
            label="Random delay before each run, e.g. 30s, 5m, 1h, 0 = none"
            ;;

        MOUNT_VOL_NAME)
            label="Volume name"
            ;;

        MOUNT_CACHE_MODE)
            label="Cache mode"
            empty="default"
            ;;

        MOUNT_CACHE_DIR)
            label="Cache directory"
            ;;

        MOUNT_CACHE_MAX_SIZE)
            label="Cache max size"
            ;;

        MOUNT_CACHE_MAX_AGE)
            label="Cache max age"
            ;;

        *)
            label="$key"
            ;;
    esac

    if [[ -n "$fallback" ]]; then
        printf '%s (%s = %s, %s)\n' "$label" "$empty" "$fallback" "$origin"
    elif [[ "$key" == "MOUNT_VOL_NAME" ]]; then
        printf '%s (empty = rclone default, remote:path)\n' "$label"
    else
        printf '%s (%s = none)\n' "$label" "$empty"
    fi
}

##
# pair_validate_value <key> <value> [context]
#
# Validates one already expanded value. Logs the reason when it is invalid.
#
# Parameters:
#   key        Pair key, such as REMOTE or LOCAL.
#   value      Value to check (paths already expanded).
#   context    Optional prefix for the error, such as file:line.
#
# Returns:
#   1 when the value is invalid or the key is unknown.
#
# shellcheck disable=SC2034 # mode_info is filled through a nameref
pair_validate_value() {
    local key="$1"
    local value="$2"
    local context="${3:-}"
    local reason=""
    local trimmed
    local modes
    local -A mode_info=()

    if [[ "$value" == *[[:cntrl:]]* ]]; then
        log_error "${context:+$context: }$key contains a control character (such as a tab)"

        return 1
    fi

    case "$key" in
        REMOTE)
            if [[ ! "$value" =~ ^[^-[:space:]:/][^:/]*: ]]; then
                reason="must be <remote>:<path>, for example onedrive:Documents"
            fi
            ;;

        LOCAL)
            trimmed="$(__pair_trim_slashes "$value")"

            if [[ "$trimmed" != /* ]]; then
                reason="must be an absolute path"
            elif [[ "$trimmed" == "/" ]]; then
                reason="must not be / (a pull would replace the whole filesystem)"
            elif [[ "$trimmed" == "$(__pair_trim_slashes "$HOME")" ]]; then
                reason="must not be your home directory itself (a pull would replace it)"
            fi
            ;;

        SYNC_MODE)
            if [[ -n "$value" ]] && ! pair_sync_mode_info "$value" mode_info; then
                printf -v modes '%s, ' "${PAIR_SYNC_MODES[@]}"
                reason="must be one of: ${modes%, }"
            fi
            ;;

        FILTER_FROM | MOUNT_CACHE_DIR)
            if [[ "$value" != /* ]]; then
                reason="must be an absolute path"
            fi
            ;;

        SCHEDULE)
            # Checked by schedule_valid (lib/schedule.sh), which runs
            # systemd-analyze; parsing never does (D71).
            ;;

        SCHEDULE_AC_POWER)
            if [[ "$value" != "true" && "$value" != "false" ]]; then
                reason="must be true or false"
            fi
            ;;

        SCHEDULE_RANDOM_DELAY)
            if [[ ! "$value" =~ ^(0|[1-9][0-9]*[smh])$ ]]; then
                reason="must be a delay such as 30s, 5m, or 1h, or 0 for none"
            fi
            ;;

        MOUNT_VOL_NAME)
            # Any name; the control-character check above is enough.
            ;;

        MOUNT_CACHE_MODE)
            if [[ "$value" != "off" && "$value" != "minimal" && "$value" != "writes" && "$value" != "full" ]]; then
                reason="must be off, minimal, writes, or full"
            fi
            ;;

        MOUNT_CACHE_MAX_SIZE)
            if [[ "$value" != "off" && ! "$value" =~ ^[0-9]+(\.[0-9]+)?[bBkKmMgGtTpP]?$ ]]; then
                reason="must be a size such as 1G or 500M, or off"
            fi
            ;;

        MOUNT_CACHE_MAX_AGE)
            if [[ ! "$value" =~ ^([0-9]+(\.[0-9]+)?(ms|s|m|h|d|w|M|y))+$ ]]; then
                reason="must be a duration such as 720h or 30d"
            fi
            ;;

        *)
            reason="unknown key"
            ;;
    esac

    if [[ -z "$reason" ]]; then
        return 0
    fi

    log_error "${context:+$context: }$key $reason"

    return 1
}

##
# pair_sync_mode_info <mode> <result_name>
#
# Describes a SYNC_MODE value. Sets these keys of the associative array:
#   DIRECTION    push (LOCAL -> REMOTE), pull (REMOTE -> LOCAL), or both
#                (bisync).
#   DELETES      What rclone deletes besides overwriting changed files.
#                dest: extra files on the destination. source: each moved
#                file, where it was moved from. none: nothing.
#
# Parameters:
#   mode           SYNC_MODE value.
#   result_name    Name of the associative array that receives the keys.
#
# Returns:
#   1 when the mode is empty or unknown; the array is left unchanged.
#
# shellcheck disable=SC2034,SC2153 # mode_info_ref writes keys to the caller's array
pair_sync_mode_info() {
    local mode="$1"
    local -n mode_info_ref="$2"
    local direction
    local deletes

    case "$mode" in
        push | pull)
            direction="$mode"
            deletes=dest
            ;;

        bisync)
            direction=both
            deletes=none
            ;;

        copy-push | copy-pull)
            direction="${mode#copy-}"
            deletes=none
            ;;

        move-push | move-pull)
            direction="${mode#move-}"
            deletes=source
            ;;

        *)
            return 1
            ;;
    esac

    mode_info_ref=([DIRECTION]="$direction" [DELETES]="$deletes")
}

##
# pair_load <pair> <config_name> [args_name]
#
# Loads a pair: parses rclonex.conf and the pair file, merges defaults
# (built-in, then rclonex.conf, then the pair file), expands paths, and
# validates every value, RCLONE_ARG lines included.
#
# Parameters:
#   pair           Pair ID.
#   config_name    Name of the associative array that receives every key in
#                  PAIR_KEYS plus PAIR (the ID). Unset values are "".
#   args_name      Optional name of the indexed array that receives the
#                  RCLONE_ARG values in file order (empty when none). They
#                  are checked whether or not it is given.
#
# Returns:
#   1 when a file is missing or invalid; every error is logged with
#   file:line or file.
#
pair_load() {
    local pair="$1"
    local config_name="$2"
    local args_name="${3:-}"
    local file

    if ! file="$(pair_file "$pair")"; then
        log_error "Invalid pair ID: $pair"

        return 1
    fi

    pair_load_file "$file" "$pair" "$config_name" "$args_name"
}

##
# pair_require_kind <pair> <kind> <config_name> <purpose>
#
# Loads a pair for a command that only works on one kind of pair, logging
# why it cannot.
#
# Parameters:
#   pair           Pair ID.
#   kind           "mount" (no SYNC_MODE) or "sync" (SYNC_MODE set).
#   config_name    Name of the associative array that receives the keys, as
#                  for pair_load.
#   purpose        What only that kind can do, ending the refusal message
#                  "only <kind> pairs <purpose>", such as "run as services".
#
# Returns:
#   2 when the pair ID is invalid, the pair is unknown or invalid, or it is
#   the other kind.
#
pair_require_kind() {
    local pair="$1"
    local kind="$2"
    local config_name="$3"
    local purpose="$4"
    local -n kind_config_ref="$config_name"

    if ! pair_valid_id "$pair"; then
        log_error "Invalid pair ID: $pair"

        return 2
    fi

    if ! pair_exists "$pair"; then
        log_error "Unknown pair: $pair"

        return 2
    fi

    if ! pair_load "$pair" "$config_name"; then
        log_error "[$pair] invalid, fix it with 'rclonex edit $pair'"

        return 2
    fi

    if [[ "$kind" == "mount" && -n "${kind_config_ref[SYNC_MODE]}" ]]; then
        log_error "[$pair] is a sync pair (SYNC_MODE=${kind_config_ref[SYNC_MODE]}); only mount pairs $purpose"

        return 2
    fi

    if [[ "$kind" == "sync" && -z "${kind_config_ref[SYNC_MODE]}" ]]; then
        log_error "[$pair] is a mount pair (no SYNC_MODE); only sync pairs $purpose"

        return 2
    fi
}

##
# pair_load_file <file> <pair> <config_name> [args_name]
#
# Same as pair_load, but reads the pair from the given file, so a command can
# validate a copy (edit) before it replaces the real pair file.
#
# Parameters:
#   file           Pair file to read.
#   pair           Pair ID stored in the PAIR key.
#   config_name    Name of the associative array that receives the keys.
#   args_name      Optional name of the indexed array that receives the
#                  RCLONE_ARG values.
#
# Returns:
#   1 when a file is missing or invalid; every error is logged.
#
# shellcheck disable=SC2034 # load_config_ref and load_args_ref write to the caller's arrays
pair_load_file() {
    local file="$1"
    local pair="$2"
    local config_name="$3"
    local args_name="${4:-}"
    local -n load_config_ref="$config_name"
    local -A load_values=()
    local -a load_args=()
    local -A load_merged=()
    local -A load_source=()
    local load_key
    local load_value
    local load_failed=0

    if [[ ! -f "$file" ]]; then
        log_error "Pair file not found: $file"

        return 1
    fi

    pair_defaults load_merged load_source || load_failed=1
    __pair_parse_file "$file" load_values PAIR_KEYS load_args || load_failed=1

    if (( load_failed )); then
        return 1
    fi

    for load_key in "${!load_values[@]}"; do
        load_merged[$load_key]="${load_values[$load_key]}"
        load_source[$load_key]="$file"
    done

    for load_key in "${__PAIR_PATH_KEYS[@]}"; do
        load_merged[$load_key]="$(pair_expand_path "${load_merged[$load_key]}")"
    done

    load_merged[LOCAL]="$(__pair_trim_slashes "${load_merged[LOCAL]}")"

    for load_key in REMOTE LOCAL; do
        if [[ -z "${load_merged[$load_key]}" ]]; then
            log_error "$file: $load_key is required"
            load_failed=1
        fi
    done

    for load_key in "${PAIR_KEYS[@]}"; do
        load_value="${load_merged[$load_key]}"

        if [[ -z "$load_value" ]]; then
            continue
        fi

        pair_validate_value "$load_key" "$load_value" "${load_source[$load_key]}" || load_failed=1
    done

    if (( load_failed )); then
        return 1
    fi

    load_config_ref=()
    load_config_ref["PAIR"]="$pair"

    for load_key in "${PAIR_KEYS[@]}"; do
        load_config_ref["$load_key"]="${load_merged[$load_key]}"
    done

    if [[ -n "$args_name" ]]; then
        local -n load_args_ref="$args_name"
        load_args_ref=("${load_args[@]}")
    fi
}

##
# pair_write <pair> <config_name>
#
# Creates a new pair file from the non-empty keys of an associative array.
# Values are written as given (not expanded). Never overwrites: the file is
# written to a temp file in pairs.d and hard-linked into place, which fails
# when the pair file already exists.
#
# Parameters:
#   pair           Pair ID.
#   config_name    Name of the associative array holding the values.
#
# Output:
#   Prints the path of the new pair file.
#
# Returns:
#   1 when the ID or a value is invalid, the pair already exists, or the file
#   cannot be written.
#
pair_write() {
    local pair="$1"
    local config_name="$2"
    local -n write_config_ref="$config_name"
    local write_file
    local write_dir
    local write_tmp
    local write_key
    local write_value
    local write_line
    local write_content

    if ! write_file="$(pair_file "$pair")"; then
        log_error "Invalid pair ID: $pair"

        return 1
    fi

    write_dir="${write_file%/*}"
    write_content="# rclonex pair: $pair"$'\n'

    for write_key in "${PAIR_KEYS[@]}"; do
        write_value="${write_config_ref[$write_key]:-}"

        if [[ -z "$write_value" ]]; then
            continue
        fi

        write_line="$(__pair_format_line "$write_key" "$write_value")" || return 1
        write_content+="$write_line"$'\n'
    done

    if [[ -e "$write_file" || -L "$write_file" ]]; then
        log_error "Pair already exists: $pair ($write_file)"

        return 1
    fi

    if ! mkdir -p -- "$write_dir"; then
        log_error "Cannot create $write_dir"

        return 1
    fi

    if ! write_tmp="$(mktemp "$write_dir/.$pair.conf.XXXXXX")"; then
        log_error "Cannot create a temporary file in $write_dir"

        return 1
    fi

    if ! printf '%s' "$write_content" > "$write_tmp"; then
        rm -f -- "$write_tmp"
        log_error "Cannot write $write_tmp"

        return 1
    fi

    if ! ln -- "$write_tmp" "$write_file" 2>/dev/null; then
        rm -f -- "$write_tmp"

        if [[ -e "$write_file" ]]; then
            log_error "Pair already exists: $pair ($write_file)"
        else
            log_error "Cannot create $write_file"
        fi

        return 1
    fi

    rm -f -- "$write_tmp"
    printf '%s\n' "$write_file"
}

##
# pair_update <pair> <changes_name>
#
# Applies key changes to a pair file in place: they are written to a temp
# copy (pair_apply_changes keeps comments and order), which replaces the
# file only when it loads as a valid pair.
#
# Parameters:
#   pair            Pair ID.
#   changes_name    Name of the associative array of KEY -> new value; an
#                   empty value removes the key.
#
# Returns:
#   1 when the copy cannot be written or is invalid, or the file cannot be
#   replaced (logged); the pair file is then unchanged.
#
# shellcheck disable=SC2034 # update_config is filled by pair_load_file
pair_update() {
    local pair="$1"
    local changes_name="$2"
    local -A update_config=()
    local update_file
    local update_tmp

    update_file="$(pair_file "$pair")" || return 1

    if ! update_tmp="$(mktemp "${update_file%/*}/.${update_file##*/}.update.XXXXXX")"; then
        log_error "Cannot create a temporary file next to $update_file"

        return 1
    fi

    if ! pair_apply_changes "$update_file" "$update_tmp" "$changes_name" PAIR_KEYS \
        || ! pair_load_file "$update_tmp" "$pair" update_config; then
        rm -f -- "$update_tmp"

        return 1
    fi

    if ! mv -f -- "$update_tmp" "$update_file"; then
        rm -f -- "$update_tmp"
        log_error "Cannot replace $update_file"

        return 1
    fi
}

##
# pair_apply_changes <src> <dest> <changes_name> <keys_name>
#
# Writes src to dest with changes applied, line by line: a KEY= line whose
# key is in changes is replaced with the new value, or left out when the new
# value is empty; every other line (comments, blank lines, other keys) is
# copied unchanged and in order. Changed keys that src does not hold are
# appended, in keys order. Values are quoted like pair_write. src itself is
# never modified.
#
# Parameters:
#   src             File to read.
#   dest            File to write (usually a temp file next to src).
#   changes_name    Name of the associative array of KEY -> new value; an
#                   empty value removes the key.
#   keys_name       Name of the indexed array of allowed keys (PAIR_KEYS or
#                   PAIR_GLOBAL_KEYS).
#
# Returns:
#   1 when a key is not allowed, a value cannot be written, src cannot be
#   read, or dest cannot be written (errors are logged).
#
pair_apply_changes() {
    local src="$1"
    local dest="$2"
    local changes_name="$3"
    local keys_name="$4"
    local -n apply_changes_ref="$changes_name"
    local -n apply_keys_ref="$keys_name"
    local -A apply_allowed=()
    local -A apply_done=()
    local apply_key
    local apply_line
    local apply_new
    local apply_content=""
    local line_pattern='^([A-Z][A-Z0-9_]*)='

    for apply_key in "${apply_keys_ref[@]}"; do
        apply_allowed[$apply_key]=1
    done

    for apply_key in "${!apply_changes_ref[@]}"; do
        if [[ -z "${apply_allowed[$apply_key]:-}" ]]; then
            log_error "Unknown key: $apply_key"

            return 1
        fi
    done

    if [[ ! -r "$src" ]]; then
        log_error "$src: cannot read file"

        return 1
    fi

    while IFS= read -r apply_line || [[ -n "$apply_line" ]]; do
        if [[ ! "$apply_line" =~ $line_pattern ]] || [[ -z "${apply_changes_ref[${BASH_REMATCH[1]}]+set}" ]]; then
            apply_content+="$apply_line"$'\n'
            continue
        fi

        apply_key="${BASH_REMATCH[1]}"

        # A second line for a changed key is dropped; the first one is replaced.
        if [[ -z "${apply_done[$apply_key]:-}" && -n "${apply_changes_ref[$apply_key]}" ]]; then
            apply_new="$(__pair_format_line "$apply_key" "${apply_changes_ref[$apply_key]}")" || return 1
            apply_content+="$apply_new"$'\n'
        fi

        apply_done[$apply_key]=1
    done < "$src"

    for apply_key in "${apply_keys_ref[@]}"; do
        if [[ -n "${apply_done[$apply_key]:-}" || -z "${apply_changes_ref[$apply_key]:-}" ]]; then
            continue
        fi

        apply_new="$(__pair_format_line "$apply_key" "${apply_changes_ref[$apply_key]}")" || return 1
        apply_content+="$apply_new"$'\n'
    done

    if ! printf '%s' "$apply_content" > "$dest"; then
        log_error "Cannot write $dest"

        return 1
    fi
}

# Prints KEY="value", or KEY='value' when the value holds a double quote.
# Returns 1 (logged) for a value holding both quotes or a control character,
# which the file format cannot represent.
__pair_format_line() {
    local key="$1"
    local value="$2"

    if [[ "$value" == *[[:cntrl:]]* ]]; then
        log_error "$key contains a control character (such as a tab or newline)"

        return 1
    fi

    if [[ "$value" == *\"* && "$value" == *\'* ]]; then
        log_error "$key cannot contain both ' and \""

        return 1
    fi

    if [[ "$value" == *\"* ]]; then
        printf "%s='%s'\n" "$key" "$value"

        return 0
    fi

    printf '%s="%s"\n' "$key" "$value"
}

# Removes trailing slashes, keeping a lone "/".
__pair_trim_slashes() {
    local value="$1"

    while [[ "$value" == */ && "$value" != "/" ]]; do
        value="${value%/}"
    done

    printf '%s\n' "$value"
}

# __pair_parse_file <file> <values_name> <allowed_name> [args_name]
#
# Reads KEY=value lines as data (never sourced). Fills the associative array
# values_name with the unquoted values of the keys listed in the indexed
# array allowed_name. With args_name, RCLONE_ARG lines may repeat and are
# appended to that indexed array in file order; without it they are errors
# (rclonex.conf, D59). Any other key is "not allowed here" with the list of
# allowed keys. Logs every problem as file:line before returning 1.
# shellcheck disable=SC2034 # parse_values_ref and parse_args_ref write to the caller's arrays
__pair_parse_file() {
    local file="$1"
    local values_name="$2"
    local allowed_name="$3"
    local args_name="${4:-}"
    local -n parse_values_ref="$values_name"
    local -n parse_allowed_ref="$allowed_name"
    local -a parse_args=()
    local -A parse_allowed=()
    local parse_line
    local parse_line_no=0
    local parse_key
    local parse_raw
    local parse_value
    local parse_failed=0
    local parse_where
    local parse_allowed_key
    local parse_allowed_list
    local line_pattern='^([A-Z][A-Z0-9_]*)=(.*)$'
    local double_pattern='^"([^"]*)"$'
    local single_pattern="^'([^']*)'$"

    parse_values_ref=()

    for parse_allowed_key in "${parse_allowed_ref[@]}"; do
        parse_allowed[$parse_allowed_key]=1
    done

    parse_allowed_list="${parse_allowed_ref[*]}"

    if [[ -n "$args_name" ]]; then
        parse_allowed[$PAIR_ARG_KEY]=1
        parse_allowed_list+=" $PAIR_ARG_KEY"
    fi

    if [[ ! -r "$file" ]]; then
        log_error "$file: cannot read file"

        return 1
    fi

    while IFS= read -r parse_line || [[ -n "$parse_line" ]]; do
        parse_line_no=$(( parse_line_no + 1 ))
        parse_where="$file:$parse_line_no"

        if [[ "$parse_line" == *$'\r'* ]]; then
            log_error "$parse_where: carriage return found (convert CRLF line endings to LF)"
            parse_failed=1
            continue
        fi

        if [[ "$parse_line" =~ ^[[:space:]]*$ || "$parse_line" =~ ^[[:space:]]*# ]]; then
            continue
        fi

        if [[ ! "$parse_line" =~ $line_pattern ]]; then
            log_error "$parse_where: malformed line, expected KEY=value"
            parse_failed=1
            continue
        fi

        parse_key="${BASH_REMATCH[1]}"
        parse_raw="${BASH_REMATCH[2]}"
        parse_raw="${parse_raw%"${parse_raw##*[![:space:]]}"}"

        if [[ -z "${parse_allowed[$parse_key]:-}" ]]; then
            log_error "$parse_where: $parse_key is not allowed here (allowed: $parse_allowed_list)"
            parse_failed=1
            continue
        fi

        if [[ -n "${parse_values_ref[$parse_key]+set}" ]]; then
            log_error "$parse_where: duplicate key $parse_key"
            parse_failed=1
            continue
        fi

        if [[ "$parse_raw" == \"* ]]; then
            if [[ ! "$parse_raw" =~ $double_pattern ]]; then
                log_error "$parse_where: $parse_key has an unterminated or invalid double-quoted value"
                parse_failed=1
                continue
            fi

            parse_value="${BASH_REMATCH[1]}"
        elif [[ "$parse_raw" == \'* ]]; then
            if [[ ! "$parse_raw" =~ $single_pattern ]]; then
                log_error "$parse_where: $parse_key has an unterminated or invalid single-quoted value"
                parse_failed=1
                continue
            fi

            parse_value="${BASH_REMATCH[1]}"
        elif [[ "$parse_raw" =~ ^[[:space:]] ]]; then
            log_error "$parse_where: whitespace after = (no spaces around =)"
            parse_failed=1
            continue
        else
            parse_value="$parse_raw"
        fi

        if [[ "$parse_key" == "$PAIR_ARG_KEY" ]]; then
            __pair_check_arg "$parse_value" "$parse_where" || parse_failed=1
            parse_args+=("$parse_value")
            continue
        fi

        parse_values_ref["$parse_key"]="$parse_value"
    done < "$file"

    if (( parse_failed )); then
        return 1
    fi

    if [[ -n "$args_name" ]]; then
        local -n parse_args_ref="$args_name"
        parse_args_ref=("${parse_args[@]}")
    fi
}

# Checks one RCLONE_ARG value (D58): a flag starting with -, written with its
# value on one line, and no control character. Nothing else is checked:
# rclonex does not know rclone's flags. Returns 1 (logged at where).
__pair_check_arg() {
    local value="$1"
    local where="$2"

    if [[ "$value" == *[[:cntrl:]]* ]]; then
        log_error "$where: $PAIR_ARG_KEY contains a control character (such as a tab)"

        return 1
    fi

    if [[ "$value" != -* ]]; then
        log_error "$where: $PAIR_ARG_KEY must be a flag starting with -, such as --bwlimit=2M (write a flag and its value on one line)"

        return 1
    fi
}
