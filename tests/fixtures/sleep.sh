#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/harness.sh"

# Starts a long sleep, records its PID, and signals that it is running, so
# the interrupt test can stop the run mid-test.
test_sleeps() {
    sleep 30 &
    printf '%s\n' "$!" > "$FIXTURE_SLEEP_PID"
    wait "$!"
}

main() {
    harness_main
}

main "$@"
