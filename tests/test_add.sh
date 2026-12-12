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
    run_tty $'nocolon\nod:\n/\n/data/docs\n1\n' "$RCLONEX_REPO_DIR/rclonex" add docs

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
    run_tty "" "$RCLONEX_REPO_DIR/rclonex" add docs -r od: -l /data/docs -s none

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

main() {
    harness_main
}

main "$@"
