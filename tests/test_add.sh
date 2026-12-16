#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

__pair_file() {
    printf '%s\n' "$RCLONEX_CONFIG_DIR/pairs.d/$1.conf"
}

test_add_with_all_options_writes_the_file() {
    mkdir -p "$HOME/Documents"

    # shellcheck disable=SC2088 # a literal ~/ is what the user types
    rclonex_run add docs --remote onedrive:Documents --local "~/Documents" --sync-mode bisync

    assert_status 0
    assert_contains "$RUN_STDERR" "[ OK ] Added pair docs"
    assert_eq '# rclonex pair: docs
REMOTE="onedrive:Documents"
LOCAL="~/Documents"
SYNC_MODE="bisync"' "$(cat "$(__pair_file docs)")"
    assert_not_contains "$RUN_STDERR" "does not exist"
    assert_contains "$RUN_STDERR" "[INFO] Advanced: extra rclone flags go in $(__pair_file docs) as RCLONE_ARG lines, edited by hand (see docs/advanced-features.md)"
    assert_not_contains "$(cat "$(__pair_file docs)")" "RCLONE_ARG"
}

test_sync_mode_is_optional_without_terminal() {
    rclonex_run add docs --remote od: --local /data/docs

    assert_status 0
    assert_not_contains "$(cat "$(__pair_file docs)")" "SYNC_MODE"
    assert_contains "$RUN_STDERR" "LOCAL /data/docs does not exist yet"
}

test_missing_values_without_terminal_is_usage_error() {
    rclonex_run add docs --remote od:

    assert_status 2
    assert_contains "$RUN_STDERR" "Missing --remote/--local (no terminal to prompt)"
    assert_no_file "$(__pair_file docs)"
}

test_short_options_match_long_ones() {
    mkdir -p "$HOME/filters"
    touch "$HOME/filters/docs.txt"

    # shellcheck disable=SC2088 # a literal ~/ is what the user types
    rclonex_run add docs -r od:Docs -l /data/docs -s push -f "~/filters/docs.txt"

    assert_status 0
    assert_eq '# rclonex pair: docs
REMOTE="od:Docs"
LOCAL="/data/docs"
SYNC_MODE="push"
FILTER_FROM="~/filters/docs.txt"' "$(cat "$(__pair_file docs)")"
    assert_not_contains "$RUN_STDERR" "FILTER_FROM"
}

test_missing_filter_file_is_a_warning() {
    rclonex_run add docs --remote od: --local /data/docs --filter-from /data/filters.txt

    assert_status 0
    assert_contains "$RUN_STDERR" "[WARN] FILTER_FROM /data/filters.txt does not exist yet"
    assert_contains "$(cat "$(__pair_file docs)")" 'FILTER_FROM="/data/filters.txt"'
}

test_relative_filter_file_is_usage_error() {
    rclonex_run add docs --remote od: --local /data/docs -f filters.txt

    assert_status 2
    assert_contains "$RUN_STDERR" "FILTER_FROM must be an absolute path"
    assert_no_file "$(__pair_file docs)"
}

test_sync_mode_none_writes_no_sync_mode() {
    rclonex_run add docs --remote od: --local /data/docs --sync-mode none

    assert_status 0
    assert_not_contains "$(cat "$(__pair_file docs)")" "SYNC_MODE"
}

test_empty_option_value_is_usage_error() {
    rclonex_run add docs --remote od: --local /data/docs --sync-mode ""

    assert_status 2
    assert_contains "$RUN_STDERR" "Option --sync-mode requires a value"
    assert_no_file "$(__pair_file docs)"
}

test_existing_pair_is_never_overwritten() {
    mkdir -p "$RCLONEX_CONFIG_DIR/pairs.d"
    printf 'original' > "$(__pair_file docs)"

    rclonex_run add docs --remote od: --local /data/docs

    assert_status 1
    assert_contains "$RUN_STDERR" "Pair already exists: docs"
    assert_eq original "$(cat "$(__pair_file docs)")"
}

test_invalid_values_are_usage_errors() {
    rclonex_run add docs --remote od: --local /
    assert_status 2
    assert_contains "$RUN_STDERR" "LOCAL must not be /"

    rclonex_run add docs --remote od: --local "~"
    assert_status 2

    rclonex_run add docs --remote od: --local "$HOME"
    assert_status 2
    assert_contains "$RUN_STDERR" "home directory"

    rclonex_run add docs --remote nocolon --local /data/docs
    assert_status 2

    rclonex_run add docs --remote od: --local /data/docs --sync-mode mirror
    assert_status 2

    assert_no_file "$(__pair_file docs)"
}

test_invalid_or_missing_pair_id_is_usage_error() {
    rclonex_run add "bad id" --remote od: --local /data/x
    assert_status 2
    assert_contains "$RUN_STDERR" "Invalid pair ID"

    rclonex_run add --remote od: --local /data/x
    assert_status 2

    rclonex_run add a b --remote od: --local /data/x
    assert_status 2
}

test_option_without_value_is_usage_error() {
    rclonex_run add docs --remote --local /data/docs

    assert_status 2
    assert_contains "$RUN_STDERR" "Option --remote requires a value"
}

test_value_with_double_quote_round_trips() {
    rclonex_run add docs --remote 'od:say "hi"' --local /data/docs

    assert_status 0
    assert_contains "$(cat "$(__pair_file docs)")" "REMOTE='od:say \"hi\"'"
}

test_interactive_prompts_for_missing_values() {
    run_tty $'onedrive:Documents\n~/Documents\n4\n' "$RCLONEX_REPO_DIR/rclonex" add docs

    assert_status 0
    assert_contains "$RUN_STDOUT" "Added pair docs"
    assert_eq '# rclonex pair: docs
REMOTE="onedrive:Documents"
LOCAL="~/Documents"
SYNC_MODE="bisync"' "$(cat "$(__pair_file docs)")"
}

test_interactive_asks_again_for_invalid_answers() {
    run_tty $'nocolon\nod:\n/\n/data/docs\n1\nn\n' "$RCLONEX_REPO_DIR/rclonex" add docs

    assert_status 0
    assert_contains "$RUN_STDOUT" "REMOTE must be <remote>:<path>"
    assert_contains "$RUN_STDOUT" "LOCAL must not be /"
    assert_eq '# rclonex pair: docs
REMOTE="od:"
LOCAL="/data/docs"' "$(cat "$(__pair_file docs)")"
}

test_interactive_asks_only_sync_mode_when_paths_given() {
    run_tty $'2\n' "$RCLONEX_REPO_DIR/rclonex" add docs --remote od: --local /data/docs

    assert_status 0
    assert_contains "$RUN_STDOUT" "Sync mode"
    assert_contains "$(cat "$(__pair_file docs)")" 'SYNC_MODE="push"'
}

test_interactive_sync_mode_none_is_not_asked() {
    run_tty $'\n' "$RCLONEX_REPO_DIR/rclonex" add docs -r od: -l /data/docs -s none

    assert_status 0
    assert_not_contains "$RUN_STDOUT" "Sync mode"
    assert_not_contains "$(cat "$(__pair_file docs)")" "SYNC_MODE"
}

test_interactive_cancel_writes_nothing() {
    run_tty $'\004' "$RCLONEX_REPO_DIR/rclonex" add docs

    assert_status 1
    assert_contains "$RUN_STDOUT" "Cancelled; nothing was written"
    assert_no_file "$(__pair_file docs)"
}

# --- mount settings (D40, D41) ----------------------------------------------

test_mount_flags_are_written_and_make_a_mount_pair() {
    rclonex_run add od -r od: -l /media/od --vol-name "My Drive" --cache-mode full \
        --cache-dir /data/cache --cache-max-size 10G --cache-max-age 30d

    assert_status 0
    assert_eq '# rclonex pair: od
REMOTE="od:"
LOCAL="/media/od"
MOUNT_VOL_NAME="My Drive"
MOUNT_CACHE_MODE="full"
MOUNT_CACHE_DIR="/data/cache"
MOUNT_CACHE_MAX_SIZE="10G"
MOUNT_CACHE_MAX_AGE="30d"' "$(cat "$(__pair_file od)")"
}

test_mount_flag_with_sync_mode_none_is_accepted() {
    rclonex_run add od -r od: -l /media/od -s none --cache-mode off

    assert_status 0
    assert_contains "$(cat "$(__pair_file od)")" 'MOUNT_CACHE_MODE="off"'
    assert_not_contains "$(cat "$(__pair_file od)")" "SYNC_MODE"
}

test_mount_flag_with_a_sync_mode_is_usage_error() {
    rclonex_run add od -r od: -l /media/od -s push --vol-name Drive

    assert_status 2
    assert_contains "$RUN_STDERR" "Mount settings only apply to mount pairs"
    assert_no_file "$(__pair_file od)"
}

test_invalid_mount_flags_are_usage_errors() {
    rclonex_run add od -r od: -l /media/od --cache-mode all
    assert_status 2
    assert_contains "$RUN_STDERR" "MOUNT_CACHE_MODE must be"

    rclonex_run add od -r od: -l /media/od --cache-dir relative
    assert_status 2

    rclonex_run add od -r od: -l /media/od --cache-max-age soon
    assert_status 2

    rclonex_run add od -r od: -l /media/od --vol-name
    assert_status 2

    assert_no_file "$(__pair_file od)"
}

test_interactive_mount_flag_skips_sync_mode_and_customize_prompts() {
    run_tty "" "$RCLONEX_REPO_DIR/rclonex" add od -r od: -l /media/od --vol-name Drive

    assert_status 0
    assert_not_contains "$RUN_STDOUT" "Sync mode"
    assert_not_contains "$RUN_STDOUT" "Customize mount settings"
    assert_contains "$(cat "$(__pair_file od)")" 'MOUNT_VOL_NAME="Drive"'
}

test_interactive_mount_settings_are_asked_on_yes() {
    mkdir -p "$RCLONEX_CONFIG_DIR"
    printf 'MOUNT_CACHE_MAX_SIZE=5G\n' > "$RCLONEX_CONFIG_DIR/rclonex.conf"

    # mode none, yes, name, cache mode Enter (default), bad dir then empty,
    # empty size, 30d age
    run_tty $'1\ny\nMy Drive\n\nrelative\n\n\n30d\n' "$RCLONEX_REPO_DIR/rclonex" add od -r od: -l /media/od

    assert_status 0
    assert_contains "$RUN_STDOUT" "Volume name (empty = rclone default, remote:path)"
    assert_contains "$RUN_STDOUT" "Cache mode (default = writes, built-in)"
    assert_contains "$RUN_STDOUT" "Cache directory (empty = $HOME/.cache/rclone, built-in)"
    assert_contains "$RUN_STDOUT" "Cache max size (empty = 5G, rclonex.conf)"
    assert_contains "$RUN_STDOUT" "MOUNT_CACHE_DIR must be an absolute path"
    assert_eq '# rclonex pair: od
REMOTE="od:"
LOCAL="/media/od"
MOUNT_VOL_NAME="My Drive"
MOUNT_CACHE_MAX_AGE="30d"' "$(cat "$(__pair_file od)")"
}

test_interactive_mount_settings_choice_is_written() {
    run_tty $'1\ny\n\n3\n\n\n\n' "$RCLONEX_REPO_DIR/rclonex" add od -r od: -l /media/od

    assert_status 0
    assert_eq '# rclonex pair: od
REMOTE="od:"
LOCAL="/media/od"
MOUNT_CACHE_MODE="minimal"' "$(cat "$(__pair_file od)")"
}

test_interactive_mount_settings_skipped_on_no_and_for_sync_pairs() {
    run_tty $'1\nn\n' "$RCLONEX_REPO_DIR/rclonex" add od -r od: -l /media/od

    assert_status 0
    assert_not_contains "$RUN_STDOUT" "Volume name"
    assert_eq $'# rclonex pair: od\nREMOTE="od:"\nLOCAL="/media/od"' "$(cat "$(__pair_file od)")"

    run_tty $'2\n' "$RCLONEX_REPO_DIR/rclonex" add docs -r od: -l /data/docs

    assert_status 0
    assert_not_contains "$RUN_STDOUT" "Customize mount settings"
}

test_interactive_cancel_in_mount_settings_writes_nothing() {
    run_tty $'1\ny\n\004' "$RCLONEX_REPO_DIR/rclonex" add od -r od: -l /media/od

    assert_status 1
    assert_contains "$RUN_STDOUT" "Cancelled; nothing was written"
    assert_no_file "$(__pair_file od)"
}

test_copy_and_move_sync_modes_are_written() {
    rclonex_run add docs --remote od: --local /data/docs --sync-mode copy-push

    assert_status 0
    assert_contains "$(cat "$(__pair_file docs)")" 'SYNC_MODE="copy-push"'

    rclonex_run add notes -r od: -l /data/notes -s move-pull

    assert_status 0
    assert_contains "$(cat "$(__pair_file notes)")" 'SYNC_MODE="move-pull"'
}

test_sync_mode_without_direction_is_usage_error() {
    rclonex_run add docs --remote od: --local /data/docs --sync-mode copy

    assert_status 2
    assert_contains "$RUN_STDERR" "SYNC_MODE must be one of:"
    assert_no_file "$(__pair_file docs)"
}

test_interactive_offers_copy_and_move_modes() {
    run_tty $'8\n' "$RCLONEX_REPO_DIR/rclonex" add docs --remote od: --local /data/docs

    assert_status 0
    assert_contains "$RUN_STDOUT" "copy-push"
    assert_contains "$(cat "$(__pair_file docs)")" 'SYNC_MODE="move-pull"'
}

test_schedule_flags_are_written_for_a_sync_pair() {
    rclonex_run add docs -r od: -l /data/docs -s copy-push --schedule 15m --on-ac-power --random-delay 2m

    assert_status 0
    assert_contains "$(cat "$(__pair_file docs)")" $'SCHEDULE="15m"\nSCHEDULE_AC_POWER="true"\nSCHEDULE_RANDOM_DELAY="2m"'
    assert_contains "$RUN_STDERR" "Enable it with 'rclonex schedule enable docs'"
    assert_no_mock_calls systemctl
}

test_schedule_flags_need_a_sync_mode_and_valid_values() {
    rclonex_run add docs -r od: -l /data/docs --schedule 15m
    assert_status 2
    assert_contains "$RUN_STDERR" "Schedule settings only apply to sync pairs"

    rclonex_run add docs -r od: -l /data/docs -s none --on-ac-power
    assert_status 2

    rclonex_run add docs -r od: -l /data/docs -s push --schedule 45m
    assert_status 2
    assert_contains "$RUN_STDERR" "45m does not divide an hour or a day evenly"

    rclonex_run add docs -r od: -l /data/docs -s push --random-delay 5min
    assert_status 2

    assert_no_file "$(__pair_file docs)"
}

test_interactive_schedule_settings_are_asked_on_yes() {
    # sync mode 2 (push), yes, bad then good schedule, AC power yes, delay
    run_tty $'2\ny\n45m\n1h\ny\n30s\n' "$RCLONEX_REPO_DIR/rclonex" add docs -r od: -l /data/docs

    assert_status 0
    assert_contains "$RUN_STDOUT" "Run it on a schedule?"
    assert_contains "$(cat "$(__pair_file docs)")" $'SCHEDULE="1h"\nSCHEDULE_AC_POWER="true"\nSCHEDULE_RANDOM_DELAY="30s"'
}

test_interactive_schedule_settings_follow_rclonex_conf_defaults() {
    mkdir -p "$RCLONEX_CONFIG_DIR"
    printf 'SCHEDULE_AC_POWER=true\nSCHEDULE_RANDOM_DELAY=5m\n' > "$RCLONEX_CONFIG_DIR/rclonex.conf"

    # push, yes, schedule, AC power default (yes), delay default
    run_tty $'2\ny\n1h\n\n\n' "$RCLONEX_REPO_DIR/rclonex" add docs -r od: -l /data/docs

    assert_status 0
    assert_contains "$RUN_STDOUT" "Only run on AC power? [Y/n]"
    assert_contains "$RUN_STDOUT" "(empty = 5m, rclonex.conf)"
    assert_not_contains "$(cat "$(__pair_file docs)")" "SCHEDULE_AC_POWER"
    assert_not_contains "$(cat "$(__pair_file docs)")" "SCHEDULE_RANDOM_DELAY"

    # AC power no opts out
    run_tty $'2\ny\n1h\nn\n\n' "$RCLONEX_REPO_DIR/rclonex" add notes -r od: -l /data/notes

    assert_status 0
    assert_contains "$(cat "$(__pair_file notes)")" 'SCHEDULE_AC_POWER="false"'
}

test_interactive_schedule_is_not_asked_with_flags_or_for_mount_pairs() {
    # "none" is not offered, so 1 is push
    run_tty $'1\n' "$RCLONEX_REPO_DIR/rclonex" add docs -r od: -l /data/docs --schedule 1d

    assert_status 0
    assert_not_contains "$RUN_STDOUT" "Run it on a schedule?"
    assert_contains "$(cat "$(__pair_file docs)")" 'SYNC_MODE="push"' 

    run_tty $'1\nn\n' "$RCLONEX_REPO_DIR/rclonex" add od -r od: -l /media/od

    assert_status 0
    assert_not_contains "$RUN_STDOUT" "Run it on a schedule?"
}

main() {
    harness_main
}

main "$@"
