#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/harness.sh"

test_fails_on_first_assert() {
    assert_eq "expected" "actual"
    touch "$FIXTURE_MARKER"
}

test_still_runs_after_a_failure() {
    assert_eq "a" "a"
}

main() {
    harness_main
}

main "$@"
