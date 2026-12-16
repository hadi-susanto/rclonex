#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

__pair() {
    mkdir -p "$RCLONEX_CONFIG_DIR/pairs.d"
    printf 'REMOTE=od:%s\nLOCAL=%s\n%s' "$1" "$SANDBOX/$1" "${2:-}" > "$RCLONEX_CONFIG_DIR/pairs.d/$1.conf"
}

test_not_mounted_is_success_without_fusermount() {
    __pair photos

    rclonex_run unmount photos

    assert_status 0
    assert_contains "$RUN_STDERR" "[photos] not mounted"
    assert_no_mock_calls fusermount3
    assert_no_mock_calls fusermount
}

test_mounted_uses_fusermount3() {
    __pair photos
    mock_reply mountpoint 0
    mock_then fusermount3 mountpoint 1

    rclonex_run unmount photos

    assert_status 0
    assert_contains "$(mock_calls fusermount3)" "fusermount3 -u $SANDBOX/photos"
    assert_contains "$RUN_STDERR" "[ OK ] [photos] unmounted"
}

test_falls_back_to_fusermount() {
    __pair photos
    mock_reply mountpoint 0
    mock_missing fusermount3

    rclonex_run unmount photos

    assert_status 0
    assert_eq "fusermount -u $SANDBOX/photos" "$(mock_calls fusermount)"
}

test_failure_hints_at_open_files_and_never_unmounts_lazily() {
    __pair photos
    mock_reply mountpoint 0
    mock_reply fusermount3 1 "" "Device or resource busy"

    rclonex_run unmount photos

    assert_status 1
    assert_contains "$RUN_STDERR" "files may still be open"
    assert_eq "fusermount3 -u $SANDBOX/photos" "$(mock_calls fusermount3)"
}

test_sync_pair_can_be_unmounted() {
    __pair docs $'SYNC_MODE=push\n'
    mock_reply mountpoint 0

    rclonex_run unmount docs

    assert_status 0
}

test_usage_errors() {
    rclonex_run unmount
    assert_status 2

    rclonex_run unmount nope
    assert_status 2
    assert_contains "$RUN_STDERR" "Unknown pair: nope"
}

test_help_forms() {
    rclonex_run unmount --help
    assert_status 0
    assert_contains "$RUN_STDOUT" "Usage: rclonex unmount <pair>"
}

# __unit_file <pair> [kind]: a managed unit file, of a kind when given.
__unit_file() {
    mkdir -p "$RCLONEX_UNIT_DIR"
    printf '# Managed by rclonex\n%s' "${2:+# Kind: $2$'\n'}" > "$RCLONEX_UNIT_DIR/rclonex-$1.service"
}

test_active_service_is_refused() {
    __pair photos
    __unit_file photos
    mock_reply mountpoint 0
    mock_reply systemctl.is-active 0 $'active\n'

    rclonex_run unmount photos

    assert_status 1
    assert_contains "$RUN_STDERR" "use 'rclonex service disable|restart photos'"
    assert_no_mock_calls fusermount3
}

test_an_active_schedule_unit_is_not_a_mount_service() {
    __pair photos
    __unit_file photos schedule
    mock_reply mountpoint 0
    mock_reply systemctl.is-active 0 $'activating\n'

    rclonex_run unmount photos

    assert_status 0
    assert_not_contains "$RUN_STDERR" "mounted by its service"
    assert_contains "$(mock_calls fusermount3)" "-u"
}

test_stale_mount_is_cleared_lazily_when_busy() {
    __pair photos
    mock_stale_mount "$SANDBOX/photos"
    mock_reply fusermount3 1 "" "Device or resource busy"
    mock_then fusermount3 fusermount3 0

    rclonex_run unmount photos

    assert_status 0
    assert_eq "fusermount3 -u $SANDBOX/photos
fusermount3 -uz $SANDBOX/photos" "$(mock_calls fusermount3)"
    assert_contains "$RUN_STDERR" "[ OK ] [photos] cleared a stale mount at $SANDBOX/photos"
}

main() {
    harness_main
}

main "$@"
