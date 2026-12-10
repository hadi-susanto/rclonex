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

main() {
    harness_main
}

main "$@"
