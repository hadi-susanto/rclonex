#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

readonly __lsf_args="--max-depth 1 --dirs-only --contimeout 15s --timeout 30s --retries 1 --low-level-retries 1"

# __pair <id> <mode> [extra lines]: a pair on remote od: with LOCAL
# $SANDBOX/<id> created as a directory. An empty mode writes no SYNC_MODE.
__pair() {
    local id="$1"
    local mode="$2"
    local extra="${3:-}"
    local content="REMOTE=od:$id"$'\n'"LOCAL=$SANDBOX/$id"$'\n'

    if [[ -n "$mode" ]]; then
        content+="SYNC_MODE=$mode"$'\n'
    fi

    mkdir -p "$RCLONEX_CONFIG_DIR/pairs.d" "$SANDBOX/$id"
    printf '%s%s' "$content" "$extra" > "$RCLONEX_CONFIG_DIR/pairs.d/$id.conf"
}

__remotes() {
    mock_reply rclone.listremotes 0 $'od:\n'
}

test_push_without_terminal_or_yes_is_usage_error() {
    __pair docs push
    __remotes

    rclonex_run sync docs

    assert_status 2
    assert_contains "$RUN_STDERR" "Confirmation required"
    assert_no_mock_calls rclone
}

test_each_mode_runs_the_right_command() {
    __pair up push
    __pair down pull
    __pair both bisync
    __remotes

    rclonex_run sync up down both -y

    assert_status 0
    assert_eq "rclone listremotes
rclone lsf $__lsf_args od:
rclone sync $SANDBOX/up od:up
rclone lsf $__lsf_args od:
rclone sync od:down $SANDBOX/down
rclone lsf $__lsf_args od:
rclone bisync $SANDBOX/both od:both" "$(mock_calls rclone)"
    assert_contains "$RUN_STDERR" "[ OK ] [up] push done"
}

test_dry_run_needs_no_confirmation_and_is_passed() {
    __pair docs push
    __remotes

    rclonex_run sync docs --dry-run

    assert_status 0
    assert_contains "$(mock_calls rclone)" "rclone sync $SANDBOX/docs od:docs --dry-run"
}

test_bisync_needs_no_confirmation() {
    __pair notes bisync
    __remotes

    rclonex_run sync notes

    assert_status 0
    assert_contains "$(mock_calls rclone)" "rclone bisync $SANDBOX/notes od:notes"
}

test_resync_is_passed_once_to_bisync() {
    __pair notes bisync
    __remotes

    rclonex_run sync notes --resync --resync

    assert_status 0
    assert_contains "$(mock_calls rclone)" "rclone bisync $SANDBOX/notes od:notes --resync"
    assert_not_contains "$(mock_calls rclone)" "--resync --resync"
}

test_resync_on_non_bisync_pair_is_usage_error() {
    __pair notes bisync
    __pair docs push
    __remotes

    rclonex_run sync notes docs --resync -y

    assert_status 2
    assert_contains "$RUN_STDERR" "--resync applies only to bisync pairs: docs"
    assert_no_mock_calls rclone
}

test_missing_sync_mode_names_every_pair() {
    __pair a ""
    __pair b ""
    __pair c push

    rclonex_run sync a b c -y

    assert_status 2
    assert_contains "$RUN_STDERR" "[a] SYNC_MODE is not set"
    assert_contains "$RUN_STDERR" "[b] SYNC_MODE is not set"
    assert_no_mock_calls rclone
}

test_unknown_or_missing_pair_is_usage_error() {
    rclonex_run sync nope -y
    assert_status 2
    assert_contains "$RUN_STDERR" "Unknown pair: nope"

    rclonex_run sync -y
    assert_status 2
    assert_contains "$RUN_STDERR" "Specify at least one pair"
}

test_missing_remote_fails_that_pair_only() {
    __pair docs push
    __pair other push
    mkdir -p "$RCLONEX_CONFIG_DIR/pairs.d"
    printf 'REMOTE=gone:x\nLOCAL=%s\nSYNC_MODE=push\n' "$SANDBOX/docs" > "$RCLONEX_CONFIG_DIR/pairs.d/docs.conf"
    __remotes

    rclonex_run sync docs other -y

    assert_status 1
    assert_contains "$RUN_STDERR" "[docs] remote 'gone' not found in rclone listremotes"
    assert_contains "$(mock_calls rclone)" "rclone sync $SANDBOX/other od:other"
    assert_not_contains "$(mock_calls rclone)" "gone:x"
}

test_unreachable_remote_fails_every_pair_and_never_syncs() {
    __pair docs push
    __pair notes bisync
    __remotes
    mock_reply rclone.lsf 1

    rclonex_run sync docs notes -y

    assert_status 1
    assert_contains "$RUN_STDERR" "[docs] remote 'od' unreachable"
    assert_contains "$RUN_STDERR" "[notes] remote 'od' unreachable"
    assert_not_contains "$(mock_calls rclone)" "rclone sync"
    assert_not_contains "$(mock_calls rclone)" "rclone bisync"
}

test_listing_failure_fails_the_pair() {
    __pair docs push
    mock_reply rclone.listremotes 1

    rclonex_run sync docs -y

    assert_status 1
    assert_contains "$RUN_STDERR" "[docs] cannot list rclone remotes"
}

test_push_needs_an_existing_local_dir_but_pull_does_not() {
    __pair up push
    __pair down pull
    rmdir "$SANDBOX/up" "$SANDBOX/down"
    __remotes

    rclonex_run sync up down -y

    assert_status 1
    assert_contains "$RUN_STDERR" "[up] LOCAL $SANDBOX/up is not a directory"
    assert_contains "$(mock_calls rclone)" "rclone sync od:down $SANDBOX/down"
}

test_failed_bisync_hints_at_resync_without_adding_it() {
    __pair notes bisync
    __remotes
    mock_reply rclone.bisync 2 "" "cannot find prior listings"

    rclonex_run sync notes

    assert_status 1
    assert_contains "$RUN_STDERR" "[notes] rclone exited with status 2"
    assert_contains "$RUN_STDERR" "needs --resync"
    assert_eq 1 "$(mock_calls rclone | grep -c bisync)" "bisync was retried"
    assert_not_contains "$(mock_calls rclone)" "--resync"
}

test_mounted_local_fails_that_pair_and_never_syncs() {
    __pair docs push
    __remotes
    mock_reply mountpoint 0

    rclonex_run sync docs -y

    assert_status 1
    assert_contains "$RUN_STDERR" "[docs] LOCAL $SANDBOX/docs is a mount point"
    assert_not_contains "$(mock_calls rclone)" "rclone sync"
}

test_filter_path_with_spaces_is_one_argument() {
    __pair docs push $'FILTER_FROM=/data/my filters.txt\n'
    __remotes

    rclonex_run sync docs -y

    assert_status 0
    assert_contains "$(mock_calls rclone)" "rclone sync $SANDBOX/docs od:docs --filter-from /data/my\\ filters.txt"
}

test_missing_rclone_fails_before_anything_runs() {
    __pair docs push
    mock_missing rclone

    rclonex_run sync docs -y

    assert_status 1
    assert_contains "$RUN_STDERR" "rclone not found on PATH"
}

test_confirmation_shows_plan_and_no_cancels() {
    __pair docs push
    __pair notes bisync
    __remotes

    run_tty $'n\n' "$RCLONEX_REPO_DIR/rclonex" sync docs notes

    assert_status 1
    assert_contains "$RUN_STDOUT" "deletes extra files on od:docs"
    assert_contains "$RUN_STDOUT" "⇄"
    assert_contains "$RUN_STDOUT" "Proceed? [y/N]"
    assert_contains "$RUN_STDOUT" "Cancelled; nothing was synced"
    assert_no_mock_calls rclone
}

test_confirmation_yes_syncs() {
    __pair docs pull
    __remotes

    run_tty $'y\n' "$RCLONEX_REPO_DIR/rclonex" sync docs

    assert_status 0
    assert_contains "$(mock_calls rclone)" "rclone sync od:docs $SANDBOX/docs"
}

test_help_forms() {
    rclonex_run sync --help
    assert_status 0
    assert_contains "$RUN_STDOUT" "Usage: rclonex sync <pair>..."

    rclonex_run help sync
    assert_status 0
}

test_stale_local_fails_that_pair_and_never_syncs() {
    __pair docs push
    __remotes
    mock_stale_mount "$SANDBOX/docs"

    rclonex_run sync docs -y

    assert_status 1
    assert_contains "$RUN_STDERR" "[docs] LOCAL $SANDBOX/docs is a mount point"
    assert_not_contains "$(mock_calls rclone)" "rclone sync"
}

main() {
    harness_main
}

main "$@"
