#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

test_no_arguments_shows_overview() {
    rclonex_run

    assert_status 0
    assert_contains "$RUN_STDOUT" "Usage: rclonex <command>"
    assert_eq "" "$RUN_STDERR"
}

test_help_forms_show_the_same_overview() {
    local overview

    rclonex_run
    overview="$RUN_STDOUT"

    rclonex_run help
    assert_status 0
    assert_eq "$overview" "$RUN_STDOUT"

    rclonex_run -h
    assert_status 0
    assert_eq "$overview" "$RUN_STDOUT"

    rclonex_run --help
    assert_status 0
    assert_eq "$overview" "$RUN_STDOUT"
}

test_unknown_leading_option_is_usage_error() {
    rclonex_run --bogus

    assert_status 2
    assert_eq "" "$RUN_STDOUT"
    assert_contains "$RUN_STDERR" "[ERR ] Unknown option: --bogus"
}

test_unknown_command_is_usage_error() {
    rclonex_run bogus

    assert_status 2
    assert_eq "" "$RUN_STDOUT"
    assert_contains "$RUN_STDERR" "Unknown command: bogus"
}

test_command_help_form_routes_to_help() {
    rclonex_run bogus help

    assert_status 2
    assert_contains "$RUN_STDERR" "Unknown command: bogus"
}

test_works_through_a_symlink_elsewhere() {
    mkdir -p "$SANDBOX/links"
    ln -s "$RCLONEX_REPO_DIR/rclonex" "$SANDBOX/links/rx"

    run_cmd "$SANDBOX/links/rx" help

    assert_status 0
    assert_contains "$RUN_STDOUT" "Usage: rclonex <command>"
}

test_inherited_paths_are_ignored() {
    export RCLONEX_ROOT=/nonexistent
    export RCLONEX_CMD=/nonexistent/cmd
    export RCLONEX_LIB=/nonexistent/lib

    rclonex_run help

    assert_status 0
    assert_contains "$RUN_STDOUT" "Usage: rclonex <command>"
}

test_router_calls_no_external_tools() {
    rclonex_run help

    assert_no_mock_calls
}

main() {
    harness_main
}

main "$@"
