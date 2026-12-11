#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

test_unmount_bin_prefers_fusermount3() {
    local bin=""

    use_lib fuse

    fuse_unmount_bin bin

    assert_eq fusermount3 "$bin"
}

test_unmount_bin_falls_back_to_fusermount() {
    local bin=""

    use_lib fuse
    mock_missing fusermount3

    fuse_unmount_bin bin

    assert_eq fusermount "$bin"
}

test_unmount_bin_fails_without_either() {
    local bin="unchanged"

    use_lib fuse
    mock_missing fusermount3 fusermount

    run_cmd fuse_unmount_bin bin

    assert_status 1
    assert_eq unchanged "$bin"
}

test_is_mounted_follows_mountpoint() {
    use_lib fuse

    run_cmd fuse_is_mounted /data/docs
    assert_status 1

    mock_reply mountpoint 0
    fuse_is_mounted /data/docs

    assert_mock_log "mountpoint -q -- /data/docs" "mountpoint -q -- /data/docs"
}

test_unmount_runs_without_double_dash_and_never_lazy() {
    use_lib fuse

    fuse_unmount "/data/my docs"

    assert_mock_log "fusermount3 -u /data/my\\ docs"
}

test_unmount_failure_and_missing_tool_return_1() {
    use_lib fuse
    mock_reply fusermount3 1 "" "Device or resource busy"

    run_cmd fuse_unmount /data/docs
    assert_status 1

    mock_missing fusermount3 fusermount
    run_cmd fuse_unmount /data/docs
    assert_status 1
    assert_contains "$RUN_STDERR" "Neither fusermount3 nor fusermount"
}

test_mount_state_tells_mounted_stale_and_none() {
    local state=""

    use_lib fuse

    fuse_mount_state /data/docs state
    assert_eq none "$state"

    mock_stale_mount /data/docs
    fuse_mount_state /data/docs state
    assert_eq stale "$state"
    fuse_is_mounted /data/docs

    mock_reply mountpoint 0
    fuse_mount_state /data/docs state
    assert_eq mounted "$state"
}

test_mount_table_match_is_exact_and_handles_escapes() {
    local state=""

    use_lib fuse
    mkdir -p "$SANDBOX/real" "$SANDBOX/my dir"
    ln -s "$SANDBOX/real" "$SANDBOX/link"
    mock_stale_mount /data/docs
    mock_stale_mount "$SANDBOX/real/m"
    mock_stale_mount "$SANDBOX/my dir/m"

    fuse_mount_state /data/docs/ state
    assert_eq stale "$state" "trailing slash"

    fuse_mount_state /data/doc state
    assert_eq none "$state" "prefix only"

    fuse_mount_state /data/docs/sub state
    assert_eq none "$state" "below the mount point"

    fuse_mount_state "$SANDBOX/link/m" state
    assert_eq stale "$state" "symlinked parent"

    fuse_mount_state "$SANDBOX/my dir/m" state
    assert_eq stale "$state" "escaped space"

    run_cmd fuse_is_mounted /data/doc
    assert_status 1
}

test_clear_stale_tries_plain_then_lazy() {
    use_lib fuse

    fuse_clear_stale /data/docs
    assert_mock_log "fusermount3 -u /data/docs"

    : > "$MOCK_LOG"
    mock_reply fusermount3 1 "" "Device or resource busy"
    mock_then fusermount3 fusermount3 0
    run_cmd fuse_clear_stale /data/docs
    assert_status 0
    assert_mock_log "fusermount3 -u /data/docs" "fusermount3 -uz /data/docs"
    assert_contains "$RUN_STDERR" "Cleared a stale mount at /data/docs"
}

test_clear_stale_fails_when_both_unmounts_fail() {
    use_lib fuse
    mock_reply fusermount3 1 "" "Device or resource busy"

    run_cmd fuse_clear_stale /data/docs
    assert_status 1
    assert_contains "$RUN_STDERR" "Cannot clear the stale mount at /data/docs"

    mock_missing fusermount3 fusermount
    run_cmd fuse_clear_stale /data/docs
    assert_status 1
    assert_contains "$RUN_STDERR" "Neither fusermount3 nor fusermount"
}

main() {
    harness_main
}

main "$@"
