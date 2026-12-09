#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

test_no_color_disables_colors() {
    use_lib color
    export NO_COLOR=1

    run_cmd color_enabled 2

    assert_status 1
}

test_no_color_wins_over_force_color() {
    use_lib color
    export NO_COLOR=1
    export FORCE_COLOR=1

    run_cmd color_enabled 2

    assert_status 1
}

test_empty_no_color_is_ignored() {
    use_lib color
    export NO_COLOR=""
    export FORCE_COLOR=1

    run_cmd color_enabled 2

    assert_status 0
}

test_force_color_enables_colors_without_tty() {
    use_lib color
    export FORCE_COLOR=1

    run_cmd color_enabled 2

    assert_status 0
}

test_force_color_zero_does_not_force() {
    use_lib color
    export FORCE_COLOR=0

    run_cmd color_enabled 2

    assert_status 1
}

test_no_tty_means_no_colors() {
    use_lib color

    run_cmd color_enabled 1

    assert_status 1
}

test_tty_means_colors() {
    local output

    output="$(script -qec "bash -c 'source \"$RCLONEX_REPO_DIR/lib/color.sh\"; color_enabled 1 && echo yes || echo no'" /dev/null)"

    assert_contains "$output" "yes"
}

test_color_code_prints_sequence_when_enabled() {
    use_lib color
    export FORCE_COLOR=1

    run_cmd color_code 1 red

    assert_status 0
    assert_eq $'\e[31m' "$RUN_STDOUT"
}

test_color_code_prints_nothing_when_disabled() {
    use_lib color
    export NO_COLOR=1

    run_cmd color_code 1 red

    assert_status 0
    assert_eq "" "$RUN_STDOUT"
}

test_color_code_rejects_unknown_name() {
    use_lib color
    export FORCE_COLOR=1

    run_cmd color_code 1 purple

    assert_status 1
    assert_eq "" "$RUN_STDOUT"
}

main() {
    harness_main
}

main "$@"
