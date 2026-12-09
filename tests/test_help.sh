#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

test_overview_lists_commands_and_exit_codes() {
    rclonex_run help

    assert_status 0
    assert_contains "$RUN_STDOUT" "Commands:"
    assert_contains "$RUN_STDOUT" "help [<command>]"
    assert_contains "$RUN_STDOUT" "Exit codes:"
}

test_help_help_shows_help_section() {
    rclonex_run help help

    assert_status 0
    assert_contains "$RUN_STDOUT" "Usage: rclonex help [<command>]"
    assert_eq "" "$RUN_STDERR"
}

test_help_option_forms_show_help_section() {
    local section

    rclonex_run help help
    section="$RUN_STDOUT"

    rclonex_run help --help
    assert_status 0
    assert_eq "$section" "$RUN_STDOUT"

    rclonex_run help -h
    assert_status 0
    assert_eq "$section" "$RUN_STDOUT"
}

test_unknown_topic_is_usage_error() {
    rclonex_run help bogus

    assert_status 2
    assert_eq "" "$RUN_STDOUT"
    assert_contains "$RUN_STDERR" "Unknown command: bogus"
}

test_too_many_topics_is_usage_error() {
    rclonex_run help help help

    assert_status 2
    assert_eq "" "$RUN_STDOUT"
}

test_unknown_option_is_usage_error() {
    rclonex_run help --bogus

    assert_status 2
    assert_contains "$RUN_STDERR" "Unknown option: --bogus"
}

main() {
    harness_main
}

main "$@"
