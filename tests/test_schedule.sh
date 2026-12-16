#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# --- lib/schedule.sh -------------------------------------------------------

test_interval_shorthands_map_to_fixed_calendars() {
    local calendar=""

    use_lib schedule

    schedule_to_calendar 15m calendar
    assert_eq "*-*-* *:00/15:00" "$calendar"
    schedule_to_calendar 1m calendar
    assert_eq "*-*-* *:00/1:00" "$calendar"
    schedule_to_calendar 6h calendar
    assert_eq "*-*-* 00/6:00:00" "$calendar"
    schedule_to_calendar 1d calendar
    assert_eq "*-*-* 00:00:00" "$calendar"
    assert_no_mock_calls systemd-analyze
}

test_uneven_intervals_are_refused_with_a_hint() {
    local calendar=""
    local error=""
    local spec

    use_lib schedule

    for spec in 45m 7m 60m 5h 24h 2d; do
        run_cmd schedule_to_calendar "$spec" calendar error
        assert_status 1
    done

    schedule_to_calendar 45m calendar error || true
    assert_contains "$error" "45m does not divide an hour or a day evenly"
    assert_contains "$error" "'*:0/45'"
}

test_calendar_expression_is_normalized_by_systemd_analyze() {
    local calendar=""

    use_lib schedule
    mock_reply systemd-analyze.calendar 0 $'  Original form: Mon..Fri 09:00\nNormalized form: Mon..Fri *-*-* 09:00:00\n    Next elapse: Mon 2026-12-21 09:00:00 WIB\n'

    schedule_to_calendar "Mon..Fri 09:00" calendar

    assert_eq "Mon..Fri *-*-* 09:00:00" "$calendar"
    assert_mock_log "systemd-analyze calendar -- Mon..Fri\\ 09:00"
}

test_calendar_without_normalized_form_is_kept_as_written() {
    local calendar=""

    use_lib schedule

    schedule_to_calendar "02:30" calendar

    assert_eq "02:30" "$calendar"
}

test_invalid_calendar_expression_is_refused() {
    local calendar=""
    local error=""

    use_lib schedule
    mock_reply systemd-analyze.calendar 1 "" "Failed to parse calendar specification"

    schedule_to_calendar "bogus" calendar error || true

    assert_contains "$error" "'bogus' is not a valid interval"
    run_cmd schedule_valid bogus
    assert_status 1
    assert_contains "$RUN_STDERR" "SCHEDULE 'bogus' is not a valid interval"
}

test_missing_systemd_analyze_refuses_calendars_only() {
    local calendar=""
    local error=""

    use_lib schedule
    mock_missing systemd-analyze

    schedule_to_calendar 15m calendar
    run_cmd schedule_to_calendar "02:30" calendar error
    assert_status 1
    schedule_to_calendar "02:30" calendar error || true
    assert_contains "$error" "systemd-analyze not found"
}

test_valid_accepts_good_specs_and_empty_is_invalid() {
    use_lib schedule

    run_cmd schedule_valid 30m
    assert_status 0
    run_cmd schedule_valid ""
    assert_status 1
}

test_next_runs_are_read_from_systemd_analyze() {
    local -a runs=()

    use_lib schedule
    mock_reply systemd-analyze.calendar 0 $'Normalized form: *-*-* *:00/15:00\n    Next elapse: Wed 2026-12-16 10:15:00 WIB\n       (in UTC): Wed 2026-12-16 03:15:00 UTC\n       From now: 5min left\n   Iteration #2: Wed 2026-12-16 10:30:00 WIB\n       (in UTC): Wed 2026-12-16 03:30:00 UTC\n   Iteration #3: Wed 2026-12-16 10:45:00 WIB\n'

    schedule_next_runs "*-*-* *:00/15:00" 3 runs

    assert_eq 3 "${#runs[@]}"
    assert_eq "Wed 2026-12-16 10:15:00 WIB" "${runs[0]}"
    assert_eq "Wed 2026-12-16 10:45:00 WIB" "${runs[2]}"
    assert_mock_log "systemd-analyze calendar --iterations=3 -- \\*-\\*-\\*\\ \\*:00/15:00"
}

test_next_runs_empty_without_output() {
    local -a runs=(stale)

    use_lib schedule

    schedule_next_runs "*-*-* 00:00:00" 3 runs

    assert_eq 0 "${#runs[@]}"
}

main() {
    harness_main
}

main "$@"
