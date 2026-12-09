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

test_mock_missing_keeps_rclonex_working() {
    mock_missing rclone

    rclonex_run help

    assert_status 0
    assert_contains "$RUN_STDOUT" "Usage: rclonex"
}

main() {
    harness_main
}

main "$@"
