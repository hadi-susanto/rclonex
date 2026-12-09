#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

test_prefixes_are_fixed_width_on_stderr() {
    use_lib log

    run_cmd log_info "info message"
    assert_eq "" "$RUN_STDOUT"
    assert_eq "[INFO] info message" "$RUN_STDERR"

    run_cmd log_warn "warn message"
    assert_eq "[WARN] warn message" "$RUN_STDERR"

    run_cmd log_error "error message"
    assert_eq "[ERR ] error message" "$RUN_STDERR"

    run_cmd log_success "done"
    assert_eq "[ OK ] done" "$RUN_STDERR"
}

test_arguments_are_joined_with_spaces() {
    use_lib log

    run_cmd log_info "a" "b c" "d"

    assert_eq "[INFO] a b c d" "$RUN_STDERR"
}

test_format_characters_are_printed_literally() {
    use_lib log

    run_cmd log_warn "100% done %s %d \\n"

    assert_eq '[WARN] 100% done %s %d \n' "$RUN_STDERR"
}

test_force_color_colors_only_the_prefix() {
    use_lib log
    export FORCE_COLOR=1

    run_cmd log_error "boom"

    assert_eq $'\e[31m[ERR ]\e[0m boom' "$RUN_STDERR"
}

test_no_color_wins_over_force_color() {
    use_lib log
    export FORCE_COLOR=1
    export NO_COLOR=1

    run_cmd log_success "plain"

    assert_eq "[ OK ] plain" "$RUN_STDERR"
}

test_log_calls_never_trip_set_e() {
    local output

    # shellcheck disable=SC2016 # expanded by the inner bash
    output="$(
        export RCLONEX_LIB="$RCLONEX_REPO_DIR/lib"
        bash -c 'set -euo pipefail; source "$RCLONEX_LIB/log.sh"; log_error x 2>/dev/null; log_warn y 2>/dev/null; echo reached'
    )"

    assert_eq "reached" "$output"
}

main() {
    harness_main
}

main "$@"
