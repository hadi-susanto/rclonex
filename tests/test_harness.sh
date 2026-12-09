#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

test_mocks_come_first_on_path() {
    assert_eq "$SANDBOX/bin/rclone" "$(command -v rclone)"
}

test_mock_missing_hides_mock_and_real_executable() {
    # A fake "real" rclone later on PATH must stay hidden too.
    mkdir -p "$SANDBOX/real"
    printf '#!/usr/bin/env bash\necho real\n' > "$SANDBOX/real/rclone"
    chmod +x "$SANDBOX/real/rclone"
    export PATH="$PATH:$SANDBOX/real"

    mock_missing rclone

    run_cmd command -v rclone
    assert_status 1
    assert_eq "$SANDBOX/bin/systemctl" "$(command -v systemctl)"
    command -v bash > /dev/null
    command -v cat > /dev/null
}

test_mock_missing_can_be_called_again() {
    mock_missing fusermount3
    mock_missing rclone

    run_cmd command -v fusermount3
    assert_status 1
    run_cmd command -v rclone
    assert_status 1
    command -v cat > /dev/null
}

test_mock_missing_keeps_rclonex_working() {
    mock_missing rclone

    rclonex_run help

    assert_status 0
    assert_contains "$RUN_STDOUT" "Usage: rclonex"
}

test_mountpoint_reports_not_mounted_by_default() {
    run_cmd mountpoint -q -- /data

    assert_status 1
}

test_mock_then_changes_another_reply() {
    mock_then rclone.mount mountpoint 0
    mock_then fusermount3 mountpoint 1

    rclone mount od: /data
    mountpoint -q -- /data

    fusermount3 -u /data
    run_cmd mountpoint -q -- /data
    assert_status 1
}

test_mock_records_its_pid() {
    local pid

    pid="$(bash -c 'echo $$; exec rclone version')"

    assert_eq "$pid" "$(cat "$MOCK_STATE/rclone.pid")"
}

main() {
    harness_main
}

main "$@"
