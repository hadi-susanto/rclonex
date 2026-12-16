#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

__pair_file() {
    printf '%s\n' "$RCLONEX_CONFIG_DIR/pairs.d/$1.conf"
}

__pair() {
    mkdir -p "$RCLONEX_CONFIG_DIR/pairs.d" "$SANDBOX/$1"
    printf 'REMOTE=od:%s\nLOCAL=%s\n' "$1" "$SANDBOX/$1" > "$(__pair_file "$1")"
    touch "$SANDBOX/$1/keep-me"
}

test_yes_removes_only_the_pair_file() {
    __pair photos

    rclonex_run remove photos -y

    assert_status 0
    assert_no_file "$(__pair_file photos)"
    assert_file "$SANDBOX/photos/keep-me"
    assert_contains "$RUN_STDERR" "[ OK ] Removed pair photos"
    assert_eq "mountpoint -q -- $SANDBOX/photos" "$(cat "$MOCK_LOG")"
}

test_without_terminal_or_yes_is_usage_error() {
    __pair photos

    rclonex_run remove photos

    assert_status 2
    assert_contains "$RUN_STDERR" "Confirmation required"
    assert_file "$(__pair_file photos)"
}

test_refused_while_a_unit_exists() {
    __pair photos
    mkdir -p "$RCLONEX_UNIT_DIR"
    printf '[Unit]\n' > "$RCLONEX_UNIT_DIR/rclonex-photos.service"

    rclonex_run remove photos -y

    assert_status 1
    assert_contains "$RUN_STDERR" "run 'rclonex service disable photos' first"
    assert_file "$(__pair_file photos)"
}

test_refused_while_mounted() {
    __pair photos
    mock_reply mountpoint 0

    rclonex_run remove photos -y

    assert_status 1
    assert_contains "$RUN_STDERR" "run 'rclonex unmount photos' first"
    assert_file "$(__pair_file photos)"
}

test_invalid_pair_warns_and_can_still_be_removed() {
    mkdir -p "$RCLONEX_CONFIG_DIR/pairs.d"
    printf 'BROKEN\n' > "$(__pair_file bad)"

    rclonex_run remove bad -y

    assert_status 0
    assert_contains "$RUN_STDERR" "mount state is unknown"
    assert_no_file "$(__pair_file bad)"
}

test_confirmation_no_keeps_and_yes_removes() {
    __pair photos

    run_tty $'n\n' "$RCLONEX_REPO_DIR/rclonex" remove photos
    assert_status 1
    assert_contains "$RUN_STDOUT" "Remove pair photos? Files in LOCAL and on the remote are not touched. [y/N]"
    assert_file "$(__pair_file photos)"

    run_tty $'y\n' "$RCLONEX_REPO_DIR/rclonex" remove photos
    assert_status 0
    assert_no_file "$(__pair_file photos)"
}

test_usage_errors() {
    rclonex_run remove -y
    assert_status 2

    rclonex_run remove nope -y
    assert_status 2
    assert_contains "$RUN_STDERR" "Unknown pair: nope"
}

test_help_forms() {
    rclonex_run remove --help
    assert_status 0
    assert_contains "$RUN_STDOUT" "Usage: rclonex remove <pair> [-y]"
}

test_refused_while_stale() {
    __pair photos
    mock_stale_mount "$SANDBOX/photos"

    rclonex_run remove photos -y

    assert_status 1
    assert_contains "$RUN_STDERR" "run 'rclonex unmount photos' first"
    assert_file "$(__pair_file photos)"
}

test_refused_while_a_schedule_exists() {
    __pair docs
    mkdir -p "$RCLONEX_UNIT_DIR"
    printf '# Managed by rclonex\n# Kind: schedule\n' > "$RCLONEX_UNIT_DIR/rclonex-docs.timer"
    printf '# Managed by rclonex\n# Kind: schedule\n' > "$RCLONEX_UNIT_DIR/rclonex-docs.service"

    rclonex_run remove docs -y

    assert_status 1
    assert_contains "$RUN_STDERR" "[docs] has a schedule; run 'rclonex schedule disable docs' first"
    assert_file "$(__pair_file docs)"
}

main() {
    harness_main
}

main "$@"
