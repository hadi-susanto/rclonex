#!/usr/bin/env bash
set -euo pipefail

# The log command (cmd/log.sh). tests/test_log.sh covers lib/log.sh.

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

readonly __ID=0123456789abcdef0123456789abcdef

__pair() {
    mkdir -p "$RCLONEX_CONFIG_DIR/pairs.d"
    printf 'REMOTE=od:%s\nLOCAL=%s\nSYNC_MODE=copy-push\n' "$1" "$SANDBOX/$1" > "$RCLONEX_CONFIG_DIR/pairs.d/$1.conf"
}

__plain() {
    printf 'journalctl --user -u rclonex-docs.service -u rclonex-docs.timer%s' "${1:-}"
}

__lookup() {
    printf 'journalctl --user -u rclonex-docs.service -n 20 -o export --output-fields=_SYSTEMD_INVOCATION_ID\\,USER_INVOCATION_ID --no-pager'
}

__by_id() {
    printf 'journalctl --user _SYSTEMD_INVOCATION_ID=%s + USER_INVOCATION_ID=%s%s' "$__ID" "$__ID" "${1:-}"
}

test_default_queries_service_and_timer() {
    __pair docs

    rclonex_run log docs

    assert_status 0
    assert_mock_log "$(__plain " -n 100")"
    assert_eq "" "$RUN_STDERR"
}

test_options_map_to_journalctl() {
    __pair docs

    rclonex_run log docs -n 20 --since today -f
    assert_status 0
    assert_mock_log "$(__plain " -n 20 --since today -f")"

    : > "$MOCK_LOG"
    rclonex_run log docs --lines all --follow
    assert_mock_log "$(__plain " -n all -f")"

    : > "$MOCK_LOG"
    rclonex_run log docs --since "2026-12-16 08:00" -- -o cat --no-pager
    assert_mock_log "$(__plain " -n 100 --since 2026-12-16\\ 08:00 -o cat --no-pager")"
}

test_journalctl_status_is_the_exit_status() {
    __pair docs
    mock_reply journalctl 1 "" "Failed to parse timestamp"

    rclonex_run log docs --since bogus

    assert_status 1
    assert_contains "$RUN_STDERR" "Failed to parse timestamp"
}

test_usage_errors_call_nothing() {
    local -a bad
    local args

    __pair docs

    for args in "" "docs other" "-bad" "docs -n 0" "docs -n x" "docs -n" "docs --since" \
        "docs --lines=20" "docs --until x" "docs --bogus"; do
        read -ra bad <<< "$args"
        rclonex_run log "${bad[@]}"
        assert_status 2
    done

    rclonex_run log "bad/id"
    assert_status 2
    assert_contains "$RUN_STDERR" "Invalid pair ID"

    assert_no_mock_calls journalctl
}

test_unknown_pair_logs_info_and_still_queries() {
    rclonex_run log docs

    assert_status 0
    assert_contains "$RUN_STDERR" "[INFO] [docs] no pair file and no unit; showing past journal entries"
    assert_mock_log "$(__plain " -n 100")"
}

test_pair_file_or_unit_alone_needs_no_info() {
    __pair docs
    rclonex_run log docs
    assert_not_contains "$RUN_STDERR" "no pair file"

    rm -- "$RCLONEX_CONFIG_DIR/pairs.d/docs.conf"
    mkdir -p "$RCLONEX_UNIT_DIR"
    printf '# Managed by rclonex\n' > "$RCLONEX_UNIT_DIR/rclonex-docs.service"
    rclonex_run log docs
    assert_status 0
    assert_not_contains "$RUN_STDERR" "no pair file"
}

test_last_shows_the_latest_run() {
    __pair docs
    mock_reply journalctl.rclonex-docs.service 0 $'__CURSOR=s1\nUSER_INVOCATION_ID='"$__ID"$'\n'

    rclonex_run log docs --last

    assert_status 0
    assert_mock_log "$(__lookup)" "$(__by_id)"

    : > "$MOCK_LOG"
    mock_reply journalctl.rclonex-docs.service 0 $'__CURSOR=s1\n_SYSTEMD_INVOCATION_ID='"$__ID"$'\n'
    rclonex_run log docs --last -n 5 -f -- -o cat
    assert_status 0
    assert_mock_log "$(__lookup)" "$(__by_id " -n 5 -f -o cat")"
}

test_last_uses_an_older_entry_when_the_newest_has_no_id() {
    __pair docs
    mock_reply journalctl.rclonex-docs.service 0 \
        $'__CURSOR=s1\n_SYSTEMD_INVOCATION_ID='"$__ID"$'\n\n__CURSOR=s2\nMESSAGE=x\n'

    rclonex_run log docs --last

    assert_status 0
    assert_mock_log "$(__lookup)" "$(__by_id)"
}

test_last_without_runs_is_info() {
    __pair docs

    rclonex_run log docs --last

    assert_status 0
    assert_contains "$RUN_STDERR" "[INFO] [docs] no runs of rclonex-docs.service in the journal"
    assert_mock_log "$(__lookup)"
}

test_last_without_ids_warns_and_shows_recent_lines() {
    __pair docs
    mock_reply journalctl.rclonex-docs.service 0 $'__CURSOR=s1\nMESSAGE=x\n'

    rclonex_run log docs --last --since today

    assert_status 0
    assert_contains "$RUN_STDERR" "[WARN] [docs] cannot find the latest run (no invocation ID); showing recent lines"
    assert_mock_log "$(__lookup)" "$(__plain " -n 100 --since today")"
}

test_last_lookup_failure_is_an_error() {
    __pair docs
    mock_reply journalctl.rclonex-docs.service 1

    rclonex_run log docs --last

    assert_status 1
    assert_contains "$RUN_STDERR" "[ERR ] [docs] cannot read the journal of rclonex-docs.service"
    assert_mock_log "$(__lookup)"
}

test_missing_journalctl_is_an_error() {
    __pair docs
    mock_missing journalctl

    rclonex_run log docs

    assert_status 1
    assert_contains "$RUN_STDERR" "journalctl not found"
}

test_help_forms() {
    local section

    rclonex_run help log
    assert_status 0
    assert_contains "$RUN_STDOUT" "Usage: rclonex log <pair>"
    section="$RUN_STDOUT"

    rclonex_run log help
    assert_eq "$section" "$RUN_STDOUT"

    rclonex_run log -h
    assert_eq "$section" "$RUN_STDOUT"

    rclonex_run log docs --help
    assert_eq "$section" "$RUN_STDOUT"

    rclonex_run help
    assert_contains "$RUN_STDOUT" "log <pair>"

    assert_no_mock_calls journalctl
}

main() {
    harness_main
}

main "$@"
