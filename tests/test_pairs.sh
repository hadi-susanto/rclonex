#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# Writes pairs.d/<name> with the given content (printf %s, no newline added).
__put() {
    local name="$1"
    local content="$2"

    mkdir -p "$RCLONEX_CONFIG_DIR/pairs.d"
    printf '%s' "$content" > "$RCLONEX_CONFIG_DIR/pairs.d/$name"
}

__put_global() {
    mkdir -p "$RCLONEX_CONFIG_DIR"
    printf '%s' "$1" > "$RCLONEX_CONFIG_DIR/rclonex.conf"
}

# --- paths and IDs ---------------------------------------------------------

test_config_dir_prefers_override_then_xdg_then_home() {
    use_lib pairs

    assert_eq "$RCLONEX_CONFIG_DIR" "$(pair_config_dir)"

    unset RCLONEX_CONFIG_DIR
    export XDG_CONFIG_HOME="$SANDBOX/xdg"
    assert_eq "$SANDBOX/xdg/rclonex" "$(pair_config_dir)"

    unset XDG_CONFIG_HOME
    assert_eq "$HOME/.config/rclonex" "$(pair_config_dir)"
}

test_mount_keys_are_every_mount_pair_key() {
    local key
    local -a expected=()

    use_lib pairs

    for key in "${PAIR_KEYS[@]}"; do
        if [[ "$key" == MOUNT_* ]]; then
            expected+=("$key")
        fi
    done

    assert_eq "${expected[*]}" "${PAIR_MOUNT_KEYS[*]}"
}

test_valid_ids() {
    local id

    use_lib pairs

    for id in a docs Docs-2 my_pair 9lives; do
        run_cmd pair_valid_id "$id"
        assert_status 0
    done

    for id in "" -docs _docs "my pair" docs.conf "a/b" ".hidden"; do
        run_cmd pair_valid_id "$id"
        assert_status 1
    done
}

test_pair_file_rejects_invalid_id() {
    use_lib pairs

    assert_eq "$RCLONEX_CONFIG_DIR/pairs.d/docs.conf" "$(pair_file docs)"

    run_cmd pair_file "../etc"
    assert_status 1
}

test_list_returns_only_loadable_pair_files_sorted() {
    local -a ids=()

    use_lib pairs
    __put b.conf ""
    __put a.conf ""
    __put .hidden.conf ""
    __put x.conf.disabled ""
    __put "bad id.conf" ""
    __put notes.txt ""
    mkdir -p "$RCLONEX_CONFIG_DIR/pairs.d/dir.conf"
    ln -s "$RCLONEX_CONFIG_DIR/pairs.d/a.conf" "$RCLONEX_CONFIG_DIR/pairs.d/link.conf"

    pair_list ids

    assert_eq "a b" "${ids[*]}"
}

test_list_without_pairs_dir_is_empty() {
    local -a ids=(stale)

    use_lib pairs
    pair_list ids

    assert_eq 0 "${#ids[@]}"
}

test_exists_requires_regular_non_symlink_file() {
    use_lib pairs
    __put real.conf ""
    ln -s "$RCLONEX_CONFIG_DIR/pairs.d/real.conf" "$RCLONEX_CONFIG_DIR/pairs.d/link.conf"

    run_cmd pair_exists real
    assert_status 0

    run_cmd pair_exists link
    assert_status 1

    run_cmd pair_exists missing
    assert_status 1
}

# --- parsing and loading ---------------------------------------------------

test_load_accepts_every_line_form() {
    local -A config=()

    use_lib pairs
    __put docs.conf $'# comment\n\n   # indented comment\nREMOTE=onedrive:My Docs\nLOCAL="/data/My Docs"\nSYNC_MODE=\'bisync\'   \nFILTER_FROM="/f/a\'b"\nMOUNT_CACHE_MAX_SIZE=500M'

    pair_load docs config

    assert_eq docs "${config[PAIR]}"
    assert_eq "onedrive:My Docs" "${config[REMOTE]}"
    assert_eq "/data/My Docs" "${config[LOCAL]}"
    assert_eq bisync "${config[SYNC_MODE]}"
    assert_eq "/f/a'b" "${config[FILTER_FROM]}"
    assert_eq 500M "${config[MOUNT_CACHE_MAX_SIZE]}"
}

test_load_fills_defaults_and_empty_keys() {
    local -A config=()

    use_lib pairs
    __put docs.conf $'REMOTE=od:\nLOCAL=/data/docs\n'

    pair_load docs config

    assert_eq "" "${config[SYNC_MODE]}"
    assert_eq "" "${config[FILTER_FROM]}"
    assert_eq writes "${config[MOUNT_CACHE_MODE]}"
    assert_eq "$HOME/.cache/rclone" "${config[MOUNT_CACHE_DIR]}"
    assert_eq 1G "${config[MOUNT_CACHE_MAX_SIZE]}"
    assert_eq 720h "${config[MOUNT_CACHE_MAX_AGE]}"
}

test_global_defaults_apply_and_pair_values_win() {
    local -A config=()

    use_lib pairs
    __put_global $'MOUNT_CACHE_MODE=full\nMOUNT_CACHE_MAX_AGE=30d\n'
    __put docs.conf $'REMOTE=od:\nLOCAL=/data/docs\nMOUNT_CACHE_MODE=minimal\n'

    pair_load docs config

    assert_eq minimal "${config[MOUNT_CACHE_MODE]}"
    assert_eq 30d "${config[MOUNT_CACHE_MAX_AGE]}"
}

test_value_errors_name_the_source_of_the_value() {
    local -A config=()

    use_lib pairs
    __put_global $'MOUNT_CACHE_MODE=all\n'
    __put docs.conf $'REMOTE=od:\nLOCAL=/data/docs\nSYNC_MODE=mirror\n'

    run_cmd pair_load docs config

    assert_status 1
    assert_contains "$RUN_STDERR" "rclonex.conf: MOUNT_CACHE_MODE must be"
    assert_contains "$RUN_STDERR" "docs.conf: SYNC_MODE must be"

    # A built-in default is never blamed on a file.
    __put_global ""
    __put docs.conf $'REMOTE=od:\nLOCAL=/data/docs\n'
    export HOME="relative-home"

    run_cmd pair_load docs config

    assert_status 1
    assert_contains "$RUN_STDERR" "built-in: MOUNT_CACHE_DIR must be an absolute path"
    assert_not_contains "$RUN_STDERR" "docs.conf"
}

test_global_file_rejects_pair_only_keys() {
    local -A config=()

    use_lib pairs
    __put_global $'REMOTE=od:\n'
    __put docs.conf $'REMOTE=od:\nLOCAL=/data/docs\n'

    run_cmd pair_load docs config

    assert_status 1
    assert_contains "$RUN_STDERR" "rclonex.conf:1: REMOTE is not allowed here (allowed: FILTER_FROM SCHEDULE_AC_POWER SCHEDULE_RANDOM_DELAY MOUNT_CACHE_MODE"
}

test_home_prefixes_are_expanded_in_path_keys_only() {
    local -A config=()

    use_lib pairs
    __put docs.conf $'REMOTE=od:~/x\nLOCAL=~/Documents/\nFILTER_FROM=$HOME/filters.txt\nMOUNT_CACHE_DIR=~/cache\n'

    pair_load docs config

    assert_eq "od:~/x" "${config[REMOTE]}"
    assert_eq "$HOME/Documents" "${config[LOCAL]}"
    assert_eq "$HOME/filters.txt" "${config[FILTER_FROM]}"
    assert_eq "$HOME/cache" "${config[MOUNT_CACHE_DIR]}"
}

test_other_variables_are_not_expanded() {
    local -A config=()

    use_lib pairs
    __put docs.conf $'REMOTE=od:\nLOCAL=$OTHER/docs\n'

    run_cmd pair_load docs config

    assert_status 1
    assert_contains "$RUN_STDERR" "LOCAL must be an absolute path"
}

test_last_line_without_newline_is_read() {
    local -A config=()

    use_lib pairs
    __put docs.conf $'REMOTE=od:\nLOCAL=/data/docs'

    pair_load docs config

    assert_eq /data/docs "${config[LOCAL]}"
}

test_every_parse_error_is_reported_with_file_and_line() {
    local -A config=()
    local file

    use_lib pairs
    __put docs.conf $'REMOTE=od:\nnot a pair line\nLOCAL= /data\nBOGUS=1\nREMOTE=again\nSYNC_MODE="push\nlower=1\n'
    file="$RCLONEX_CONFIG_DIR/pairs.d/docs.conf"

    run_cmd pair_load docs config

    assert_status 1
    assert_contains "$RUN_STDERR" "$file:2: malformed line"
    assert_contains "$RUN_STDERR" "$file:3: whitespace after ="
    assert_contains "$RUN_STDERR" "$file:4: BOGUS is not allowed here (allowed: REMOTE LOCAL"
    assert_contains "$RUN_STDERR" "MOUNT_CACHE_MAX_AGE RCLONE_ARG)"
    assert_contains "$RUN_STDERR" "$file:5: duplicate key REMOTE"
    assert_contains "$RUN_STDERR" "$file:6: SYNC_MODE has an unterminated"
    assert_contains "$RUN_STDERR" "$file:7: malformed line"
}

test_crlf_is_rejected() {
    local -A config=()

    use_lib pairs
    __put docs.conf $'REMOTE=od:\r\nLOCAL=/data/docs\r\n'

    run_cmd pair_load docs config

    assert_status 1
    assert_contains "$RUN_STDERR" "docs.conf:1: carriage return"
}

test_required_keys_are_reported() {
    local -A config=()

    use_lib pairs
    __put docs.conf $'SYNC_MODE=push\n'

    run_cmd pair_load docs config

    assert_status 1
    assert_contains "$RUN_STDERR" "REMOTE is required"
    assert_contains "$RUN_STDERR" "LOCAL is required"
}

test_invalid_values_are_reported() {
    local -A config=()

    use_lib pairs
    __put docs.conf $'REMOTE=noremote\nLOCAL=relative/path\nSYNC_MODE=mirror\nMOUNT_CACHE_MODE=all\nMOUNT_CACHE_MAX_SIZE=lots\nMOUNT_CACHE_MAX_AGE=forever\nFILTER_FROM=filters.txt\n'

    run_cmd pair_load docs config

    assert_status 1
    assert_contains "$RUN_STDERR" "REMOTE must be <remote>:<path>"
    assert_contains "$RUN_STDERR" "LOCAL must be an absolute path"
    assert_contains "$RUN_STDERR" "SYNC_MODE must be one of: push, pull, bisync,"
    assert_contains "$RUN_STDERR" "MOUNT_CACHE_MODE must be off"
    assert_contains "$RUN_STDERR" "MOUNT_CACHE_MAX_SIZE must be a size"
    assert_contains "$RUN_STDERR" "MOUNT_CACHE_MAX_AGE must be a duration"
    assert_contains "$RUN_STDERR" "FILTER_FROM must be an absolute path"
}

test_local_may_not_be_root_or_home() {
    local value

    use_lib pairs

    for value in / // "$HOME" "$HOME/"; do
        run_cmd pair_validate_value LOCAL "$value"
        assert_status 1
    done

    run_cmd pair_validate_value LOCAL "$HOME/Documents"
    assert_status 0
}

test_control_characters_are_rejected() {
    use_lib pairs

    run_cmd pair_validate_value LOCAL $'/data/a\tb'

    assert_status 1
    assert_contains "$RUN_STDERR" "control character"
}

test_valid_sizes_and_durations() {
    local value

    use_lib pairs

    for value in off 1G 500M 1.5G 10; do
        run_cmd pair_validate_value MOUNT_CACHE_MAX_SIZE "$value"
        assert_status 0
    done

    for value in 720h 30d 1h30m 1.5h 1w 6M 1y 500ms; do
        run_cmd pair_validate_value MOUNT_CACHE_MAX_AGE "$value"
        assert_status 0
    done
}

# --- writing ---------------------------------------------------------------

test_write_round_trips_through_load() {
    # shellcheck disable=SC2088 # a literal ~/ is written to the file
    local -A input=(
        [REMOTE]="onedrive:My Docs"
        [LOCAL]="~/Docs"
        [SYNC_MODE]="push"
        [FILTER_FROM]='/f/say "hi"'
    )
    local -A config=()
    local file

    use_lib pairs

    file="$(pair_write docs input)"
    pair_load docs config

    assert_eq "$RCLONEX_CONFIG_DIR/pairs.d/docs.conf" "$file"
    assert_eq "onedrive:My Docs" "${config[REMOTE]}"
    assert_eq "$HOME/Docs" "${config[LOCAL]}"
    assert_eq push "${config[SYNC_MODE]}"
    assert_eq '/f/say "hi"' "${config[FILTER_FROM]}"
    assert_contains "$(cat "$file")" 'LOCAL="~/Docs"'
    assert_contains "$(cat "$file")" "FILTER_FROM='/f/say \"hi\"'"
}

test_write_never_overwrites() {
    local -A input=([REMOTE]="od:" [LOCAL]="/data/new")

    use_lib pairs
    __put docs.conf "original"

    run_cmd pair_write docs input

    assert_status 1
    assert_contains "$RUN_STDERR" "Pair already exists: docs"
    assert_eq "original" "$(cat "$RCLONEX_CONFIG_DIR/pairs.d/docs.conf")"
}

test_write_rejects_both_quote_kinds() {
    local -A input=([REMOTE]="od:" [LOCAL]="/data/a'b\"c")

    use_lib pairs

    run_cmd pair_write docs input

    assert_status 1
    assert_no_file "$RCLONEX_CONFIG_DIR/pairs.d/docs.conf"
}

test_write_leaves_no_temp_files() {
    local -A input=([REMOTE]="od:" [LOCAL]="/data/docs")

    use_lib pairs

    pair_write docs input >/dev/null
    run_cmd pair_write docs input

    assert_eq "docs.conf" "$(ls -A "$RCLONEX_CONFIG_DIR/pairs.d")"
}

# --- mount volume name, defaults, global file -----------------------------

test_vol_name_is_a_pair_key_but_not_a_global_one() {
    local -A config=()

    use_lib pairs
    __put docs.conf $'REMOTE=od:\nLOCAL=/media/od\nMOUNT_VOL_NAME="My OneDrive"\n'

    pair_load docs config
    assert_eq "My OneDrive" "${config[MOUNT_VOL_NAME]}"

    __put_global $'MOUNT_VOL_NAME=x\n'
    run_cmd pair_global_valid

    assert_status 1
    assert_contains "$RUN_STDERR" "MOUNT_VOL_NAME is not allowed here"
}

test_defaults_are_built_in_then_global() {
    local -A values=()
    local -A sources=()

    use_lib pairs

    pair_defaults values sources
    assert_eq writes "${values[MOUNT_CACHE_MODE]}"
    assert_eq "$HOME/.cache/rclone" "${values[MOUNT_CACHE_DIR]}"
    assert_eq "" "${values[MOUNT_VOL_NAME]}"
    assert_eq built-in "${sources[MOUNT_CACHE_MODE]}"

    __put_global $'MOUNT_CACHE_MODE=full\nMOUNT_CACHE_DIR=~/c\n'
    pair_defaults values sources
    assert_eq full "${values[MOUNT_CACHE_MODE]}"
    # shellcheck disable=SC2088 # the literal ~/ as written in the file
    assert_eq "~/c" "${values[MOUNT_CACHE_DIR]}" "defaults are not expanded"
    assert_eq "$RCLONEX_CONFIG_DIR/rclonex.conf" "${sources[MOUNT_CACHE_MODE]}"
    assert_eq built-in "${sources[MOUNT_CACHE_MAX_AGE]}"

    __put_global $'BROKEN\n'
    run_cmd pair_defaults values sources
    assert_status 1
}

test_global_valid_checks_a_given_file() {
    use_lib pairs
    printf 'MOUNT_CACHE_MODE=all\n' > "$SANDBOX/other.conf"

    run_cmd pair_global_valid "$SANDBOX/other.conf"

    assert_status 1
    assert_contains "$RUN_STDERR" "other.conf: MOUNT_CACHE_MODE must be"

    run_cmd pair_global_valid
    assert_status 0
}

test_global_template_is_valid_and_sets_nothing() {
    local -A values=()

    use_lib pairs
    pair_global_template > "$SANDBOX/template.conf"

    pair_global_valid "$SANDBOX/template.conf"
    pair_read_values "$SANDBOX/template.conf" values PAIR_GLOBAL_KEYS
    assert_eq 0 "${#values[@]}"
    assert_contains "$(cat "$SANDBOX/template.conf")" '#MOUNT_CACHE_MODE="writes"'
}

test_global_create_writes_the_template_once() {
    use_lib pairs

    pair_global_create

    assert_eq "$(pair_global_template)" "$(cat "$RCLONEX_CONFIG_DIR/rclonex.conf")"
    assert_eq "rclonex.conf" "$(ls -A "$RCLONEX_CONFIG_DIR")" "temporary file left behind"

    printf 'MOUNT_CACHE_MODE=full\n' > "$RCLONEX_CONFIG_DIR/rclonex.conf"
    pair_global_create

    assert_eq "MOUNT_CACHE_MODE=full" "$(cat "$RCLONEX_CONFIG_DIR/rclonex.conf")"
}

test_global_create_fails_when_the_directory_cannot_be_made() {
    use_lib pairs
    printf 'x' > "$SANDBOX/file"
    export RCLONEX_CONFIG_DIR="$SANDBOX/file/rclonex"

    run_cmd pair_global_create

    assert_status 1
    assert_contains "$RUN_STDERR" "Cannot create $SANDBOX/file/rclonex"
}

# --- pair_apply_changes ----------------------------------------------------

test_apply_replaces_appends_removes_and_keeps_comments() {
    local -A changes=(
        [LOCAL]="/media/new"
        [MOUNT_CACHE_MODE]=""
        [MOUNT_VOL_NAME]="My Drive"
        [FILTER_FROM]=""
    )

    use_lib pairs
    printf '%s\n' '# my pair' 'REMOTE=od:' '' '# where it goes' "LOCAL='/media/old'" 'MOUNT_CACHE_MODE=full' > "$SANDBOX/src.conf"

    pair_apply_changes "$SANDBOX/src.conf" "$SANDBOX/dest.conf" changes PAIR_KEYS

    assert_eq $'# my pair\nREMOTE=od:\n\n# where it goes\nLOCAL="/media/new"\nMOUNT_VOL_NAME="My Drive"' "$(cat "$SANDBOX/dest.conf")"
    assert_eq "LOCAL='/media/old'" "$(sed -n 5p "$SANDBOX/src.conf")" "src is untouched"
}

test_apply_handles_a_last_line_without_newline_and_duplicates() {
    local -A changes=([LOCAL]="/b")

    use_lib pairs
    printf 'LOCAL=/a\nLOCAL=/a2\nREMOTE=od:' > "$SANDBOX/src.conf"

    pair_apply_changes "$SANDBOX/src.conf" "$SANDBOX/dest.conf" changes PAIR_KEYS

    assert_eq $'LOCAL="/b"\nREMOTE=od:' "$(cat "$SANDBOX/dest.conf")"
}

# shellcheck disable=SC2034 # the arrays are read by name
test_apply_quotes_like_pair_write() {
    local -A changes=([FILTER_FROM]='/f/say "hi"')

    use_lib pairs
    printf 'REMOTE=od:\n' > "$SANDBOX/src.conf"

    pair_apply_changes "$SANDBOX/src.conf" "$SANDBOX/dest.conf" changes PAIR_KEYS

    assert_contains "$(cat "$SANDBOX/dest.conf")" "FILTER_FROM='/f/say \"hi\"'"
}

# shellcheck disable=SC2034 # the arrays are read by name
test_apply_refuses_bad_values_and_unknown_keys() {
    local -A both=([LOCAL]="/a'b\"c")
    local -A newline=([LOCAL]=$'/a\nREMOTE=evil:')
    local -A unknown=([MOUNT_VOL_NAME]="x")

    use_lib pairs
    printf 'REMOTE=od:\n' > "$SANDBOX/src.conf"

    run_cmd pair_apply_changes "$SANDBOX/src.conf" "$SANDBOX/dest.conf" both PAIR_KEYS
    assert_status 1
    assert_contains "$RUN_STDERR" "cannot contain both"

    run_cmd pair_apply_changes "$SANDBOX/src.conf" "$SANDBOX/dest.conf" newline PAIR_KEYS
    assert_status 1
    assert_contains "$RUN_STDERR" "control character"

    run_cmd pair_apply_changes "$SANDBOX/src.conf" "$SANDBOX/dest.conf" unknown PAIR_GLOBAL_KEYS
    assert_status 1
    assert_contains "$RUN_STDERR" "Unknown key: MOUNT_VOL_NAME"
    assert_no_file "$SANDBOX/dest.conf"

    run_cmd pair_apply_changes "$SANDBOX/missing.conf" "$SANDBOX/dest.conf" both PAIR_KEYS
    assert_status 1
}

test_library_never_sources_or_evals_config() {
    local found

    # shellcheck disable=SC2016 # the pattern matches a literal $RCLONEX_LIB
    found="$(grep -nE '(^|[[:space:];])(source|\.|eval)[[:space:]]' "$RCLONEX_REPO_DIR/lib/pairs.sh" | grep -v 'source "\$RCLONEX_LIB/log.sh"' || true)"

    assert_eq "" "$found" "pairs.sh must not source or eval anything but its libraries"
}

test_every_sync_mode_validates_and_others_are_listed() {
    local mode

    use_lib pairs

    for mode in "${PAIR_SYNC_MODES[@]}"; do
        run_cmd pair_validate_value SYNC_MODE "$mode"
        assert_status 0
    done

    for mode in copy move copy-both Push; do
        run_cmd pair_validate_value SYNC_MODE "$mode"
        assert_status 1
        assert_contains "$RUN_STDERR" "SYNC_MODE must be one of: push, pull, bisync, copy-push, copy-pull, move-push, move-pull"
    done
}

test_sync_mode_info_describes_every_mode() {
    local -A info=()
    local line
    local mode

    use_lib pairs

    for line in push:push:dest pull:pull:dest bisync:both:none \
        copy-push:push:none copy-pull:pull:none move-push:push:source move-pull:pull:source; do
        mode="${line%%:*}"
        pair_sync_mode_info "$mode" info
        assert_eq "$line" "$mode:${info[DIRECTION]}:${info[DELETES]}"
    done

    assert_eq 7 "${#PAIR_SYNC_MODES[@]}"
}

# shellcheck disable=SC2034 # info is read by name through run_cmd
test_sync_mode_info_fails_for_empty_or_unknown_mode() {
    local -A info=([DIRECTION]=kept)

    use_lib pairs

    run_cmd pair_sync_mode_info "" info
    assert_status 1

    run_cmd pair_sync_mode_info copy info
    assert_status 1

    pair_sync_mode_info mirror info || true
    assert_eq kept "${info[DIRECTION]}"
}

# --- RCLONE_ARG (D57-D59, D61) ----------------------------------------------

# shellcheck disable=SC2034 # the arrays are read by name
test_rclone_args_load_in_file_order_as_literal_arguments() {
    local -A config=()
    local -a args=(stale)

    use_lib pairs
    __put docs.conf $'REMOTE=od:\nRCLONE_ARG=--bwlimit=2M\nLOCAL=/data/docs\nRCLONE_ARG="--backup-dir=od:Old Inbox"\nRCLONE_ARG=\'--exclude=~/x\'\nRCLONE_ARG=--bwlimit=2M\n'

    pair_load docs config args

    assert_eq 4 "${#args[@]}"
    assert_eq "--bwlimit=2M|--backup-dir=od:Old Inbox|--exclude=~/x|--bwlimit=2M" "$(IFS='|'; printf '%s' "${args[*]}")"
    assert_eq /data/docs "${config[LOCAL]}"
    assert_eq "" "${config[RCLONE_ARG]:-}"
}

# shellcheck disable=SC2034 # the arrays are read by name
test_pair_without_rclone_args_loads_an_empty_array() {
    local -A config=()
    local -a args=(stale)

    use_lib pairs
    __put docs.conf $'REMOTE=od:\nLOCAL=/data/docs\n'

    pair_load docs config args

    assert_eq 0 "${#args[@]}"
}

test_rclone_arg_repeats_but_other_keys_stay_unique() {
    local -A config=()
    local file="$RCLONEX_CONFIG_DIR/pairs.d/docs.conf"

    use_lib pairs
    __put docs.conf $'REMOTE=od:\nLOCAL=/data/docs\nRCLONE_ARG=-v\nRCLONE_ARG=-v\nREMOTE=od:x\n'

    run_cmd pair_load docs config

    assert_status 1
    assert_contains "$RUN_STDERR" "$file:5: duplicate key REMOTE"
    assert_not_contains "$RUN_STDERR" "duplicate key RCLONE_ARG"
}

test_rclone_arg_must_be_a_flag_even_without_the_args_array() {
    local -A config=()
    local file="$RCLONEX_CONFIG_DIR/pairs.d/docs.conf"

    use_lib pairs
    __put docs.conf $'REMOTE=od:\nLOCAL=/data/docs\nRCLONE_ARG=\nRCLONE_ARG=--bwlimit\nRCLONE_ARG=2M\nRCLONE_ARG="--a\tb"\n'

    run_cmd pair_load docs config

    assert_status 1
    assert_contains "$RUN_STDERR" "$file:3: RCLONE_ARG must be a flag starting with -, such as --bwlimit=2M (write a flag and its value on one line)"
    assert_contains "$RUN_STDERR" "$file:5: RCLONE_ARG must be a flag starting with -"
    assert_contains "$RUN_STDERR" "$file:6: RCLONE_ARG contains a control character"
    assert_not_contains "$RUN_STDERR" "$file:4:"
}

test_rclone_arg_in_rclonex_conf_is_refused() {
    local -A config=()

    use_lib pairs
    __put docs.conf $'REMOTE=od:\nLOCAL=/data/docs\n'
    __put_global $'MOUNT_CACHE_MODE=full\nRCLONE_ARG=--fast-list\n'

    run_cmd pair_load docs config
    assert_status 1
    assert_contains "$RUN_STDERR" "rclonex.conf:2: RCLONE_ARG is not allowed here"

    run_cmd pair_global_valid
    assert_status 1
    assert_contains "$RUN_STDERR" "rclonex.conf:2: RCLONE_ARG is not allowed here"
}

# shellcheck disable=SC2034 # the arrays are read by name
test_read_values_returns_rclone_args_only_when_asked() {
    local -A values=()
    local -a args=()

    use_lib pairs
    printf 'REMOTE=od:\nRCLONE_ARG=-v\nRCLONE_ARG=--fast-list\n' > "$SANDBOX/p.conf"

    pair_read_values "$SANDBOX/p.conf" values PAIR_KEYS args
    assert_eq "-v --fast-list" "${args[*]}"
    assert_eq od: "${values[REMOTE]}"

    run_cmd pair_read_values "$SANDBOX/p.conf" values PAIR_KEYS
    assert_status 1
    assert_contains "$RUN_STDERR" "p.conf:2: RCLONE_ARG is not allowed here"
}

# shellcheck disable=SC2034 # the arrays are read by name
test_apply_changes_keeps_rclone_arg_lines_and_order() {
    local -A changes=([LOCAL]="/b" [SYNC_MODE]="push")

    use_lib pairs
    printf 'RCLONE_ARG=-v\nLOCAL=/a\nRCLONE_ARG="--backup-dir=od:Old x"\nREMOTE=od:\n' > "$SANDBOX/src.conf"

    pair_apply_changes "$SANDBOX/src.conf" "$SANDBOX/dest.conf" changes PAIR_KEYS

    assert_eq $'RCLONE_ARG=-v\nLOCAL="/b"\nRCLONE_ARG="--backup-dir=od:Old x"\nREMOTE=od:\nSYNC_MODE="push"' "$(cat "$SANDBOX/dest.conf")"
}

# shellcheck disable=SC2034 # the arrays are read by name
test_file_keys_ignore_rclone_arg() {
    local -a keys=()

    use_lib pairs
    __put docs.conf $'RCLONE_ARG=-v\nREMOTE=od:\nLOCAL=/data/docs\n'

    pair_file_keys docs keys

    assert_eq "REMOTE LOCAL" "${keys[*]}"
}

# --- schedule keys ----------------------------------------------------------

test_schedule_keys_load_for_a_sync_pair() {
    local -A config=()

    __put docs.conf $'REMOTE=od:Docs\nLOCAL=/srv/docs\nSYNC_MODE=push\nSCHEDULE="Mon..Fri 09:00"\nSCHEDULE_AC_POWER=true\nSCHEDULE_RANDOM_DELAY=2m\n'
    use_lib pairs

    pair_load docs config

    assert_eq "Mon..Fri 09:00" "${config[SCHEDULE]}"
    assert_eq "true" "${config[SCHEDULE_AC_POWER]}"
    assert_eq "2m" "${config[SCHEDULE_RANDOM_DELAY]}"
    assert_no_mock_calls systemd-analyze
}

test_schedule_option_values_are_checked() {
    local -A config=()

    __put a.conf $'REMOTE=od:A\nLOCAL=/srv/a\nSYNC_MODE=push\nSCHEDULE_AC_POWER=yes\n'
    __put b.conf $'REMOTE=od:B\nLOCAL=/srv/b\nSYNC_MODE=push\nSCHEDULE_RANDOM_DELAY=5min\n'
    use_lib pairs

    run_cmd pair_load a config
    assert_status 1
    assert_contains "$RUN_STDERR" "SCHEDULE_AC_POWER must be true or false"

    run_cmd pair_load b config
    assert_status 1
    assert_contains "$RUN_STDERR" "SCHEDULE_RANDOM_DELAY must be a delay such as 30s, 5m, or 1h"
}

test_schedule_is_refused_in_rclonex_conf() {
    local -A values=()
    local -A sources=()

    __put_global $'SCHEDULE=15m\n'
    use_lib pairs

    run_cmd pair_defaults values sources

    assert_status 1
    assert_contains "$RUN_STDERR" "SCHEDULE is not allowed here"
}

test_rclonex_conf_sets_schedule_defaults_a_pair_overrides() {
    local -A config=()

    __put_global $'SCHEDULE_AC_POWER=true\nSCHEDULE_RANDOM_DELAY=5m\n'
    __put docs.conf $'REMOTE=od:\nLOCAL=/data/docs\nSYNC_MODE=push\n'
    __put notes.conf $'REMOTE=od:\nLOCAL=/data/notes\nSYNC_MODE=push\nSCHEDULE_AC_POWER=false\nSCHEDULE_RANDOM_DELAY=0\n'
    use_lib pairs

    pair_load docs config
    assert_eq "true 5m" "${config[SCHEDULE_AC_POWER]} ${config[SCHEDULE_RANDOM_DELAY]}"

    pair_load notes config
    assert_eq "false 0" "${config[SCHEDULE_AC_POWER]} ${config[SCHEDULE_RANDOM_DELAY]}"

    __put_global $'SCHEDULE_RANDOM_DELAY=5min\n'
    run_cmd pair_global_valid
    assert_status 1
    assert_contains "$RUN_STDERR" "SCHEDULE_RANDOM_DELAY must be a delay"
}

# --- pair_require_kind -----------------------------------------------------

test_require_kind_loads_a_pair_of_that_kind() {
    local -A config=()

    __put photos.conf $'REMOTE=od:Photos\nLOCAL=/srv/photos\n'
    __put docs.conf $'REMOTE=od:Docs\nLOCAL=/srv/docs\nSYNC_MODE=push\n'
    use_lib pairs

    run_cmd pair_require_kind photos mount config "run as services"
    assert_status 0
    assert_eq "od:Photos" "${config[REMOTE]}"

    run_cmd pair_require_kind docs sync config "run on a schedule"
    assert_status 0
    assert_eq "push" "${config[SYNC_MODE]}"
}

test_require_kind_refuses_the_other_kind() {
    local -A config=()

    __put photos.conf $'REMOTE=od:Photos\nLOCAL=/srv/photos\n'
    __put docs.conf $'REMOTE=od:Docs\nLOCAL=/srv/docs\nSYNC_MODE=push\n'
    use_lib pairs

    run_cmd pair_require_kind docs mount config "run as services"
    assert_status 2
    assert_contains "$RUN_STDERR" "[docs] is a sync pair (SYNC_MODE=push); only mount pairs run as services"

    run_cmd pair_require_kind photos sync config "run on a schedule"
    assert_status 2
    assert_contains "$RUN_STDERR" "[photos] is a mount pair (no SYNC_MODE); only sync pairs run on a schedule"
}

test_require_kind_refuses_bad_unknown_and_invalid_pairs() {
    local -A config=()

    __put broken.conf $'REMOTE=od:Broken\n'
    use_lib pairs

    run_cmd pair_require_kind "bad id" mount config "run as services"
    assert_status 2
    assert_contains "$RUN_STDERR" "Invalid pair ID: bad id"

    run_cmd pair_require_kind nope mount config "run as services"
    assert_status 2
    assert_contains "$RUN_STDERR" "Unknown pair: nope"

    run_cmd pair_require_kind broken mount config "run as services"
    assert_status 2
    assert_contains "$RUN_STDERR" "[broken] invalid, fix it with 'rclonex edit broken'"
}

main() {
    harness_main
}

main "$@"
