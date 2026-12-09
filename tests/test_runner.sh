#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

__fixtures="$RCLONEX_TESTS_DIR/fixtures"

# Runs the runner on fixture files with its own TMPDIR inside the sandbox.
__run_runner() {
    mkdir -p "$SANDBOX/tmp"
    TMPDIR="$SANDBOX/tmp" run_cmd "$RCLONEX_TESTS_DIR/run.sh" "$@"
}

__now_ms() {
    local now

    now="$(date +%s%N)"
    printf '%s' "$(( now / 1000000 ))"
}

# Starts the runner as its own process group (job control on, so SIGINT is
# not ignored), waits until the sleeping fixture runs, sends the signal to
# the runner's group, and checks that everything stops at once.
__assert_signal_stops_run() {
    local signal="$1"
    local runner_pid
    local sleep_pid=""
    local status=0
    local started
    local elapsed
    local waited=0

    export FIXTURE_SLEEP_PID="$SANDBOX/sleep.pid"
    export FIXTURE_CANARY="$SANDBOX/canary"
    mkdir -p "$SANDBOX/tmp"

    set -m
    TMPDIR="$SANDBOX/tmp" "$RCLONEX_TESTS_DIR/run.sh" \
        "$__fixtures/sleep.sh" "$__fixtures/canary.sh" \
        >"$SANDBOX/runner.out" 2>&1 &
    runner_pid=$!
    set +m

    while [[ ! -s "$FIXTURE_SLEEP_PID" ]] && (( waited < 100 )); do
        sleep 0.1
        waited=$(( waited + 1 ))
    done

    assert_file "$FIXTURE_SLEEP_PID"
    read -r sleep_pid < "$FIXTURE_SLEEP_PID"

    started="$(__now_ms)"
    kill "-$signal" -- "-$runner_pid"
    wait "$runner_pid" || status=$?
    elapsed=$(( $(__now_ms) - started ))

    assert_eq 130 "$status" "runner exit status after SIG$signal"

    if (( elapsed > 3000 )); then
        __harness_fail "runner took ${elapsed}ms to stop after SIG$signal"

        return 1
    fi

    assert_no_file "$FIXTURE_CANARY"
    assert_contains "$(cat "$SANDBOX/runner.out")" "Interrupted"
    assert_eq "" "$(ls -A "$SANDBOX/tmp")" "runner temp root left behind"

    if kill -0 "$sleep_pid" 2>/dev/null; then
        __harness_fail "sleep started by the test file is still running (pid $sleep_pid)"
        kill "$sleep_pid" 2>/dev/null || true

        return 1
    fi
}

test_passing_file_exits_zero() {
    __run_runner "$__fixtures/pass.sh"

    assert_status 0
    assert_contains "$RUN_STDOUT" "ok   pass.sh::test_passes"
    assert_contains "$RUN_STDOUT" "1 passed, 0 failed"
    assert_eq "" "$(ls -A "$SANDBOX/tmp")" "runner temp root left behind"
}

test_failing_assert_exits_one_and_names_the_test() {
    export FIXTURE_MARKER="$SANDBOX/marker"

    __run_runner "$__fixtures/fail.sh" "$__fixtures/pass.sh"

    assert_status 1
    assert_contains "$RUN_STDOUT" "FAIL fail.sh::test_fails_on_first_assert"
    assert_contains "$RUN_STDOUT" "expected: expected"
    assert_contains "$RUN_STDOUT" "ok   fail.sh::test_still_runs_after_a_failure"
    assert_contains "$RUN_STDOUT" "ok   pass.sh::test_passes"
    assert_contains "$RUN_STDOUT" "2 passed, 1 failed"
    assert_no_file "$FIXTURE_MARKER"
}

test_missing_file_is_usage_error() {
    __run_runner "$SANDBOX/nope.sh"

    assert_status 2
    assert_contains "$RUN_STDERR" "No such test file"
}

test_sigint_stops_the_run_immediately() {
    __assert_signal_stops_run INT
}

test_sigterm_stops_the_run_immediately() {
    __assert_signal_stops_run TERM
}

main() {
    harness_main
}

main "$@"
