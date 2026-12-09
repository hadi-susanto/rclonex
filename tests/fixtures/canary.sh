#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/harness.sh"

# Must never run after an interrupt.
test_canary() {
    touch "$FIXTURE_CANARY"
}

main() {
    harness_main
}

main "$@"
