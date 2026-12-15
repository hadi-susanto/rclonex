#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# Holds lock <name> from a background process until the test kills it. The
# holder writes the test shell's $$ into the lock file.
__hold() {
    local name="$1"
    local ready="$SANDBOX/.held-$name"
    local fd
    local holder

    (
        lock_acquire "$name" fd holder
        : > "$ready"
        exec sleep 60
    ) &
    __holder_pid=$!

    while [[ ! -e "$ready" ]]; do
        sleep 0.05
    done
}

test_acquire_release_and_acquire_again() {
    local fd=""
    local holder=""

    use_lib lock

    lock_acquire sync-a fd holder
    assert_eq 1 "$(( fd >= 3 ))" "no descriptor returned"
    assert_eq "$$" "$(< "$RCLONEX_LOCK_DIR/sync-a.lock")"
    lock_release "$fd"

    lock_acquire sync-a fd holder
    lock_release "$fd"
}

test_held_lock_returns_1_with_the_holder_pid() {
    local fd=""
    local holder=""
    local status=0

    use_lib lock
    __hold sync-a

    lock_acquire sync-a fd holder || status=$?

    kill "$__holder_pid"
    assert_eq 1 "$status"
    assert_eq "$$" "$holder"
    assert_eq "" "$fd"
}

test_lock_of_a_killed_holder_is_free_and_file_stays() {
    local fd=""
    local holder=""

    use_lib lock
    __hold sync-a
    kill -9 "$__holder_pid"
    wait "$__holder_pid" 2>/dev/null || true

    assert_file "$RCLONEX_LOCK_DIR/sync-a.lock"
    lock_acquire sync-a fd holder
    lock_release "$fd"
}

test_other_names_are_independent() {
    local fd=""
    local holder=""

    use_lib lock
    __hold sync-a

    lock_acquire sync-b fd holder

    kill "$__holder_pid"
    lock_release "$fd"
}

test_directory_order() {
    use_lib lock

    assert_eq "$SANDBOX/locks" "$(lock_dir)"
    assert_eq "$SANDBOX/locks/sync-a.lock" "$(lock_path sync-a)"

    unset RCLONEX_LOCK_DIR
    export XDG_RUNTIME_DIR="$SANDBOX/run"
    assert_eq "$SANDBOX/run/rclonex" "$(lock_dir)"

    unset XDG_RUNTIME_DIR
    assert_eq "$HOME/.local/state/rclonex/locks" "$(lock_dir)"

    export XDG_STATE_HOME="$SANDBOX/state"
    assert_eq "$SANDBOX/state/rclonex/locks" "$(lock_dir)"
}

test_new_directory_is_private() {
    local fd=""
    local holder=""

    use_lib lock
    export RCLONEX_LOCK_DIR="$SANDBOX/new/locks"

    lock_acquire sync-a fd holder
    lock_release "$fd"

    assert_eq 700 "$(stat -c %a "$SANDBOX/new/locks")"
}

test_missing_flock_returns_2() {
    local fd=""
    local holder=""

    use_lib lock
    mock_missing flock

    run_cmd lock_acquire sync-a fd holder

    assert_status 2
    assert_contains "$RUN_STDERR" "flock not found (util-linux); cannot lock sync-a"
}

test_unwritable_directory_returns_2() {
    local fd=""
    local holder=""

    use_lib lock
    export RCLONEX_LOCK_DIR="$SANDBOX/file/locks"
    : > "$SANDBOX/file"

    run_cmd lock_acquire sync-a fd holder

    assert_status 2
    assert_contains "$RUN_STDERR" "Cannot create the lock directory $SANDBOX/file/locks"
}

main() {
    harness_main
}

main "$@"
