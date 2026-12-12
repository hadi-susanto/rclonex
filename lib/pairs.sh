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
    MOUNT_CACHE_MODE
    MOUNT_CACHE_DIR
    MOUNT_CACHE_MAX_SIZE
    MOUNT_CACHE_MAX_AGE
)

# Keys rclonex.conf may set as defaults for every pair.
# shellcheck disable=SC2034 # passed by name to __pair_parse_file
declare -gra PAIR_GLOBAL_KEYS=(
    FILTER_FROM
    MOUNT_CACHE_MODE
    MOUNT_CACHE_DIR
    MOUNT_CACHE_MAX_SIZE
    MOUNT_CACHE_MAX_AGE
)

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
# pair_global_valid
#
# Parses rclonex.conf and validates its values, with paths expanded.
#
# Returns:
#   1 when the file is unreadable or invalid; every error is logged.
#
pair_global_valid() {
    local -A global_values=()
    local global_file
    local global_key
    local global_value
    local global_failed=0

    global_file="$(pair_config_dir)/rclonex.conf"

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
    local keys_file
    local keys_key

    keys_ref=()
    keys_file="$(pair_file "$pair")" || return 1
    __pair_parse_file "$keys_file" keys_values PAIR_KEYS || return 1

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
# pair_load <pair> <config_name>
#
# Loads a pair: parses rclonex.conf and the pair file, merges defaults
# (built-in, then rclonex.conf, then the pair file), expands paths, and
# validates every value.
#
# Parameters:
#   pair           Pair ID.
#   config_name    Name of the associative array that receives every key in
#                  PAIR_KEYS plus PAIR (the ID). Unset values are "".
#
# Returns:
#   1 when a file is missing or invalid; every error is logged with
#   file:line or file.
#
pair_load() {
    local pair="$1"
    local config_name="$2"
    local file

    if ! file="$(pair_file "$pair")"; then
        log_error "Invalid pair ID: $pair"

        return 1
    fi

    pair_load_file "$file" "$pair" "$config_name"
}

##
# pair_load_file <file> <pair> <config_name>
#
# Same as pair_load, but reads the pair from the given file, so a command can
# validate a copy (edit) before it replaces the real pair file.
#
# Parameters:
#   file           Pair file to read.
#   pair           Pair ID stored in the PAIR key.
#   config_name    Name of the associative array that receives the keys.
#
# Returns:
#   1 when a file is missing or invalid; every error is logged.
#
# shellcheck disable=SC2034 # load_config_ref writes to the caller's array
pair_load_file() {
    local file="$1"
    local pair="$2"
    local config_name="$3"
    local -n load_config_ref="$config_name"
    local -A load_global=()
    local -A load_values=()
    local -A load_source=()
    local global_file
    local load_key
    local load_value
    local load_failed=0

    if [[ ! -f "$file" ]]; then
        log_error "Pair file not found: $file"

        return 1
    fi

    global_file="$(pair_config_dir)/rclonex.conf"

    if [[ -f "$global_file" ]]; then
        __pair_parse_file "$global_file" load_global PAIR_GLOBAL_KEYS || load_failed=1
    fi

    __pair_parse_file "$file" load_values PAIR_KEYS || load_failed=1

    if (( load_failed )); then
        return 1
    fi

    local -A load_merged=(
        [REMOTE]=""
        [LOCAL]=""
        [SYNC_MODE]=""
        [FILTER_FROM]=""
        [MOUNT_CACHE_MODE]="writes"
        [MOUNT_CACHE_DIR]="$HOME/.cache/rclone"
        [MOUNT_CACHE_MAX_SIZE]="1G"
        [MOUNT_CACHE_MAX_AGE]="720h"
    )

    for load_key in "${PAIR_KEYS[@]}"; do
        load_source[$load_key]="default"
    done

    for load_key in "${!load_global[@]}"; do
        load_merged[$load_key]="${load_global[$load_key]}"
        load_source[$load_key]="$global_file"
    done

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

        if [[ "$write_value" == *\"* && "$write_value" == *\'* ]]; then
            log_error "$write_key cannot contain both ' and \""

            return 1
        fi

        if [[ "$write_value" == *\"* ]]; then
            write_content+="$write_key='$write_value'"$'\n'
        else
            write_content+="$write_key=\"$write_value\""$'\n'
        fi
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

# Removes trailing slashes, keeping a lone "/".
__pair_trim_slashes() {
    local value="$1"

    while [[ "$value" == */ && "$value" != "/" ]]; do
        value="${value%/}"
    done

    printf '%s\n' "$value"
}

# __pair_parse_file <file> <values_name> <allowed_name>
#
# Reads KEY=value lines as data (never sourced). Fills the associative array
# values_name with the unquoted values of the keys listed in the indexed
# array allowed_name. Logs every problem as file:line before returning 1.
# shellcheck disable=SC2034 # parse_values_ref writes to the caller's array
__pair_parse_file() {
    local file="$1"
    local values_name="$2"
    local allowed_name="$3"
    local -n parse_values_ref="$values_name"
    local -n parse_allowed_ref="$allowed_name"
    local -A parse_allowed=()
    local parse_line
    local parse_line_no=0
    local parse_key
    local parse_raw
    local parse_value
    local parse_failed=0
    local parse_where
    local parse_allowed_key
    local line_pattern='^([A-Z][A-Z0-9_]*)=(.*)$'
    local double_pattern='^"([^"]*)"$'
    local single_pattern="^'([^']*)'$"

    parse_values_ref=()

    for parse_allowed_key in "${parse_allowed_ref[@]}"; do
        parse_allowed[$parse_allowed_key]=1
    done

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
            log_error "$parse_where: unknown key $parse_key"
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

        parse_values_ref["$parse_key"]="$parse_value"
    done < "$file"

    if (( parse_failed )); then
        return 1
    fi
}
