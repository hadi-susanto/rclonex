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
    assert_contains "$RUN_STDERR" "[notes] bisync also fails while another bisync of these paths holds rclone's lock"
}

test_failed_copy_has_no_bisync_lock_hint() {
    __pair docs copy-push
    __remotes
    mock_reply rclone.copy 1

    rclonex_run sync docs

    assert_status 1
    assert_not_contains "$RUN_STDERR" "rclone's lock"
}

# Holds the lock of sync-<pair> from a background process until the test
# kills it; prints nothing. The holder writes the test shell's $$.
# shellcheck disable=SC2034 # lock_acquire fills fd and holder through namerefs
__hold_lock() {
    local pair="$1"
    local ready="$SANDBOX/.held-$pair"
    local fd
    local holder

    (
        use_lib lock
        lock_acquire "sync-$pair" fd holder
        : > "$ready"
        exec sleep 60
    ) &
    __holder_pid=$!

    while [[ ! -e "$ready" ]]; do
        sleep 0.05
    done
}

test_locked_pair_fails_with_pid_and_path_and_others_run() {
    __pair a copy-push
    __pair b copy-push
    __remotes
    __hold_lock a

    rclonex_run sync a b

    kill "$__holder_pid"
    assert_status 1
    assert_contains "$RUN_STDERR" "[a] already syncing (PID $$, lock $RCLONEX_LOCK_DIR/sync-a.lock); wait for it, or stop it with 'kill $$'"
    assert_contains "$(mock_calls rclone)" "rclone copy $SANDBOX/b od:b"
    assert_not_contains "$(mock_calls rclone)" "od:a"
}

test_dry_run_takes_the_lock_too() {
    __pair a copy-push
    __remotes
    __hold_lock a

    rclonex_run sync a --dry-run

    kill "$__holder_pid"
    assert_status 1
    assert_contains "$RUN_STDERR" "[a] already syncing"
    assert_no_mock_calls rclone
}

# shellcheck disable=SC2034 # lock_acquire fills holder through a nameref
test_lock_is_free_after_a_failed_run() {
    local fd
    local holder

    __pair a copy-push
    __remotes
    mock_reply rclone.copy 1
    rclonex_run sync a
    assert_status 1
    assert_file "$RCLONEX_LOCK_DIR/sync-a.lock"

    use_lib lock
    lock_acquire sync-a fd holder
    lock_release "$fd"
}

test_missing_flock_never_syncs() {
    __pair a copy-push
    __remotes
    mock_missing flock

    rclonex_run sync a

    assert_status 1
    assert_contains "$RUN_STDERR" "flock not found"
    assert_contains "$RUN_STDERR" "[a] not synced: it cannot be locked"
    assert_not_contains "$(mock_calls rclone)" "copy"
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
    assert_contains "$RUN_STDOUT" "  notes  bisync  $SANDBOX/notes  ↔  od:notes"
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

test_copy_and_move_modes_run_the_right_command() {
    __pair cup copy-push
    __pair cdown copy-pull
    __pair mup move-push
    __pair mdown move-pull
    __remotes

    rclonex_run sync cup cdown mup mdown -y

    assert_status 0
    assert_eq "rclone listremotes
rclone lsf $__lsf_args od:
rclone copy $SANDBOX/cup od:cup
rclone lsf $__lsf_args od:
rclone copy od:cdown $SANDBOX/cdown
rclone lsf $__lsf_args od:
rclone move $SANDBOX/mup od:mup
rclone lsf $__lsf_args od:
rclone move od:mdown $SANDBOX/mdown" "$(mock_calls rclone)"
    assert_contains "$RUN_STDERR" "[INFO] [mdown] move-pull od:mdown → $SANDBOX/mdown"$'\n'"[INFO] [mdown] rclone move od:mdown $SANDBOX/mdown"
    assert_contains "$RUN_STDERR" "[ OK ] [cup] copy-push done"
}

test_copy_needs_no_confirmation() {
    __pair up copy-push
    __pair down copy-pull
    __remotes

    rclonex_run sync up down

    assert_status 0
    assert_contains "$(mock_calls rclone)" "rclone copy $SANDBOX/up od:up"
    assert_contains "$(mock_calls rclone)" "rclone copy od:down $SANDBOX/down"
}

test_move_without_terminal_or_yes_is_usage_error() {
    local mode

    __remotes

    for mode in move-push move-pull; do
        __pair docs "$mode"

        rclonex_run sync docs

        assert_status 2
        assert_contains "$RUN_STDERR" "Confirmation required"
        assert_no_mock_calls rclone
    done
}

test_move_dry_run_needs_no_confirmation() {
    __pair docs move-push
    __remotes

    rclonex_run sync docs --dry-run

    assert_status 0
    assert_contains "$(mock_calls rclone)" "rclone move $SANDBOX/docs od:docs --dry-run"
}

test_resync_on_copy_or_move_pair_is_usage_error() {
    __pair docs copy-push
    __pair notes move-pull
    __remotes

    rclonex_run sync docs notes --resync -y

    assert_status 2
    assert_contains "$RUN_STDERR" "--resync applies only to bisync pairs: docs notes"
    assert_no_mock_calls rclone
}

test_push_direction_needs_local_dir_but_pull_direction_does_not() {
    __pair cup copy-push
    __pair mup move-push
    __pair cdown copy-pull
    __pair mdown move-pull
    rmdir "$SANDBOX/cup" "$SANDBOX/mup" "$SANDBOX/cdown" "$SANDBOX/mdown"
    __remotes

    rclonex_run sync cup mup cdown mdown -y

    assert_status 1
    assert_contains "$RUN_STDERR" "[cup] LOCAL $SANDBOX/cup is not a directory"
    assert_contains "$RUN_STDERR" "[mup] LOCAL $SANDBOX/mup is not a directory"
    assert_contains "$(mock_calls rclone)" "rclone copy od:cdown $SANDBOX/cdown"
    assert_contains "$(mock_calls rclone)" "rclone move od:mdown $SANDBOX/mdown"
    assert_not_contains "$(mock_calls rclone)" "rclone copy $SANDBOX/cup"
    assert_not_contains "$(mock_calls rclone)" "rclone move $SANDBOX/mup"
}

test_plan_shows_direction_and_deletions_per_mode() {
    __pair a push
    __pair moved move-pull
    __pair c copy-push
    __remotes

    run_tty $'n\n' "$RCLONEX_REPO_DIR/rclonex" sync a moved c

    assert_status 1
    assert_contains "$RUN_STDOUT" "  a      push       $SANDBOX/a  →  od:a  (deletes extra files on od:a)"
    assert_contains "$RUN_STDOUT" "  moved  move-pull  od:moved"
    assert_contains "$RUN_STDOUT" "→  $SANDBOX/moved  (deletes moved files from od:moved)"
    assert_contains "$RUN_STDOUT" "  c      copy-push  $SANDBOX/c  →  od:c"$'\n'
    assert_no_mock_calls rclone
}

test_args_after_double_dash_go_to_rclone_last_and_in_order() {
    __pair docs push
    __remotes

    rclonex_run sync docs --dry-run -- -v --bwlimit 2M --exclude "a b"

    assert_status 0
    assert_eq "rclone sync $SANDBOX/docs od:docs --dry-run -v --bwlimit 2M --exclude a\\ b" "$(mock_calls rclone | tail -n 1)"
}

test_args_after_double_dash_go_to_every_pair() {
    __pair a push
    __pair b bisync
    __remotes

    rclonex_run sync a b -y -- -v

    assert_status 0
    assert_contains "$(mock_calls rclone)" "rclone sync $SANDBOX/a od:a -v"
    assert_contains "$(mock_calls rclone)" "rclone bisync $SANDBOX/b od:b -v"
}

test_options_and_pairs_after_double_dash_are_rclone_args() {
    __pair docs bisync
    __remotes

    rclonex_run sync -- docs
    assert_status 2
    assert_contains "$RUN_STDERR" "Specify at least one pair"

    rclonex_run sync docs -- --resync --bogus docs --
    assert_status 0
    assert_contains "$(mock_calls rclone)" "rclone bisync $SANDBOX/docs od:docs --resync --bogus docs --"
}

test_unknown_option_before_double_dash_is_usage_error() {
    __pair docs bisync
    __remotes

    rclonex_run sync docs --verbose -- -v

    assert_status 2
    assert_contains "$RUN_STDERR" "Unknown option: --verbose"
    assert_no_mock_calls rclone
}

test_empty_double_dash_passes_nothing() {
    __pair docs bisync
    __remotes

    rclonex_run sync docs --

    assert_status 0
    assert_eq "rclone bisync $SANDBOX/docs od:docs" "$(mock_calls rclone | tail -n 1)"
}

test_args_after_double_dash_never_skip_the_confirmation() {
    __pair docs push
    __remotes

    rclonex_run sync docs -- --dry-run

    assert_status 2
    assert_contains "$RUN_STDERR" "Confirmation required"
    assert_no_mock_calls rclone
}

test_run_log_shows_the_direction_then_the_full_quoted_command() {
    __pair docs bisync $'FILTER_FROM=/data/my filters.txt\n'
    __remotes

    rclonex_run sync docs -- --bwlimit 2M

    assert_status 0
    assert_contains "$RUN_STDERR" "[INFO] [docs] bisync $SANDBOX/docs ↔ od:docs"$'\n'"[INFO] [docs] rclone bisync $SANDBOX/docs od:docs --filter-from /data/my\\ filters.txt --bwlimit 2M"
}

test_plan_shows_the_full_command_under_each_pair() {
    __pair docs push
    __pair notes bisync
    __remotes

    run_tty $'n\n' "$RCLONEX_REPO_DIR/rclonex" sync docs notes -- --delete-before

    assert_status 1
    assert_contains "$RUN_STDOUT" "(deletes extra files on od:docs)"$'\n'"    rclone sync $SANDBOX/docs od:docs --delete-before"
    assert_contains "$RUN_STDOUT" "    rclone bisync $SANDBOX/notes od:notes --delete-before"
    assert_no_mock_calls rclone
}

test_rclone_args_come_after_dry_run_and_before_double_dash_args() {
    __pair docs push $'RCLONE_ARG=--bwlimit=2M\nRCLONE_ARG="--backup-dir=od:Old x"\n'
    __remotes

    rclonex_run sync docs --dry-run -- -v

    assert_status 0
    assert_eq "rclone sync $SANDBOX/docs od:docs --dry-run --bwlimit=2M --backup-dir=od:Old\\ x -v" "$(mock_calls rclone | tail -n 1)"
    assert_contains "$RUN_STDERR" "[INFO] [docs] rclone sync $SANDBOX/docs od:docs --dry-run --bwlimit=2M --backup-dir=od:Old\\ x -v"
}

test_each_pair_gets_only_its_own_rclone_args() {
    __pair a bisync $'RCLONE_ARG=--fast-list\n'
    __pair b bisync
    __remotes

    rclonex_run sync a b

    assert_status 0
    assert_contains "$(mock_calls rclone)" "rclone bisync $SANDBOX/a od:a --fast-list"
    assert_eq "rclone bisync $SANDBOX/b od:b" "$(mock_calls rclone | tail -n 1)"
}

test_plan_shows_the_rclone_args() {
    __pair docs push $'RCLONE_ARG=--delete-before\n'
    __remotes

    run_tty $'n\n' "$RCLONEX_REPO_DIR/rclonex" sync docs -- -v

    assert_status 1
    assert_contains "$RUN_STDOUT" "    rclone sync $SANDBOX/docs od:docs --delete-before -v"
    assert_no_mock_calls rclone
}

test_invalid_rclone_arg_makes_the_pair_invalid() {
    __pair docs bisync $'RCLONE_ARG=2M\n'
    __remotes

    rclonex_run sync docs

    assert_status 2
    assert_contains "$RUN_STDERR" "docs.conf:4: RCLONE_ARG must be a flag starting with -"
    assert_no_mock_calls rclone
}

main() {
    harness_main
}

main "$@"
