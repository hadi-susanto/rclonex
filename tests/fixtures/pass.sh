#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/harness.sh"

test_passes() {
    assert_eq "a" "a"
}

main() {
    harness_main
}

main "$@"
