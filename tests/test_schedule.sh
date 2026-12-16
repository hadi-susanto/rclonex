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

# --- helpers for the command tests -----------------------------------------

# __pair <id> <mode> [extra lines]: a pair on od:<id> with LOCAL
# $SANDBOX/<id>; an empty mode makes a mount pair.
__pair() {
    local content="REMOTE=od:$1"$'\n'"LOCAL=$SANDBOX/$1"$'\n'

    if [[ -n "$2" ]]; then
        content+="SYNC_MODE=$2"$'\n'
    fi

    mkdir -p "$RCLONEX_CONFIG_DIR/pairs.d" "$SANDBOX/$1"
    printf '%s%s' "$content" "${3:-}" > "$RCLONEX_CONFIG_DIR/pairs.d/$1.conf"
}

__pair_text() {
    cat "$RCLONEX_CONFIG_DIR/pairs.d/$1.conf"
}

__service() {
    printf '%s\n' "$RCLONEX_UNIT_DIR/rclonex-$1.service"
}

__timer() {
    printf '%s\n' "$RCLONEX_UNIT_DIR/rclonex-$1.timer"
}

# A healthy environment: remote od exists, the manager's PATH has the mocks.
__env() {
    mock_reply rclone.listremotes 0 $'od:\n'
    mock_reply systemctl.show-environment 0 "PATH=$SANDBOX/bin:/usr/bin:/bin"$'\n'
}

# --- router ----------------------------------------------------------------

test_router_actions_and_help() {
    local args

    rclonex_run schedule
    assert_status 2
    assert_contains "$RUN_STDERR" "Specify an action"

    rclonex_run schedule start docs
    assert_status 2
    assert_contains "$RUN_STDERR" "Unknown action: start"

    for args in "--help" "enable -h" "status --help"; do
        # shellcheck disable=SC2086 # split the forms on purpose
        rclonex_run schedule $args
        assert_status 0
        assert_contains "$RUN_STDOUT" "Usage: rclonex schedule enable <pair>"
    done

    rclonex_run help schedule
    assert_contains "$RUN_STDOUT" "Used by the units:"
    assert_no_mock_calls systemctl
}

# --- enable ----------------------------------------------------------------

test_enable_writes_keys_units_and_starts_the_timer() {
    __pair docs copy-push $'# my docs\n'
    __env

    rclonex_run schedule enable docs --schedule 15m -y

    assert_status 0
    assert_contains "$(__pair_text docs)" "# my docs"
    assert_contains "$(__pair_text docs)" "SCHEDULE="
    assert_contains "$(__pair_text docs)" "15m"
    assert_contains "$(cat "$(__service docs)")" "ExecStart=$RCLONEX_REPO_DIR/rclonex sync docs -y"
    assert_contains "$(cat "$(__timer docs)")" "OnCalendar=*-*-* *:00/15:00"
    assert_file "$RCLONEX_UNIT_DIR/rclonex-notify@.service"
    assert_contains "$(mock_calls systemctl)" "systemctl --user daemon-reload"
    assert_contains "$(mock_calls systemctl)" "systemctl --user enable --now rclonex-docs.timer"
    assert_not_contains "$(mock_calls systemctl)" "restart"
    assert_contains "$RUN_STDERR" "[ OK ] [docs] schedule enabled"
    assert_not_contains "$RUN_STDERR" "linger"
}

test_enable_writes_ac_power_and_random_delay() {
    __pair docs copy-push
    __env

    rclonex_run schedule enable docs --schedule 1h --on-ac-power --random-delay 2m -y

    assert_status 0
    assert_contains "$(__pair_text docs)" "SCHEDULE_AC_POWER="
    assert_contains "$(__pair_text docs)" "SCHEDULE_RANDOM_DELAY="
    assert_contains "$(cat "$(__service docs)")" "ConditionACPower=true"
    assert_contains "$(cat "$(__timer docs)")" "RandomizedDelaySec=2m"
}

test_enable_uses_the_pair_files_schedule() {
    __pair docs copy-push $'SCHEDULE=1d\n'
    __env

    rclonex_run schedule enable docs -y

    assert_status 0
    assert_contains "$(cat "$(__timer docs)")" "OnCalendar=*-*-* 00:00:00"
}

test_plan_shows_command_schedule_runs_and_deletions() {
    __pair docs push $'SCHEDULE=15m\n'
    __env
    mock_reply systemd-analyze.calendar 0 $'    Next elapse: Wed 2026-12-16 10:15:00 WIB\n   Iteration #2: Wed 2026-12-16 10:30:00 WIB\n   Iteration #3: Wed 2026-12-16 10:45:00 WIB\n'

    rclonex_run schedule enable docs -y

    assert_status 0
    assert_contains "$RUN_STDERR" "[INFO] About to schedule:"
    assert_contains "$RUN_STDERR" "docs  push  $SANDBOX/docs  →  od:docs  (deletes extra files on od:docs)"
    assert_contains "$RUN_STDERR" "    rclone sync $SANDBOX/docs od:docs"
    assert_contains "$RUN_STDERR" "  schedule  15m (*-*-* *:00/15:00)"
    assert_contains "$RUN_STDERR" "  next      Wed 2026-12-16 10:15:00 WIB, Wed 2026-12-16 10:30:00 WIB, Wed 2026-12-16 10:45:00 WIB"
    assert_contains "$RUN_STDERR" "every scheduled run syncs without asking (-y)"
    assert_contains "$RUN_STDERR" "next run Wed 2026-12-16 10:15:00 WIB"
}

test_enable_warns_about_the_first_bisync_run() {
    __pair notes bisync $'SCHEDULE=1h\n'
    __env

    rclonex_run schedule enable notes -y

    assert_status 0
    assert_contains "$RUN_STDERR" "the first bisync run needs 'rclonex sync notes --resync'"
}

test_enable_without_terminal_needs_yes_and_a_schedule() {
    __pair docs copy-push
    __env

    rclonex_run schedule enable docs -y
    assert_status 2
    assert_contains "$RUN_STDERR" "has no SCHEDULE"

    rclonex_run schedule enable docs --schedule 15m
    assert_status 2
    assert_contains "$RUN_STDERR" "Confirmation required"

    assert_no_file "$(__timer docs)"
    assert_no_mock_calls systemctl
}

test_enable_answer_no_changes_nothing() {
    __pair docs copy-push
    __env

    run_tty $'n\n' "$RCLONEX_REPO_DIR/rclonex" schedule enable docs --schedule 15m

    assert_status 1
    assert_contains "$RUN_STDOUT" "Enable this schedule?"
    assert_contains "$RUN_STDOUT" "Cancelled; nothing was changed"
    assert_not_contains "$(__pair_text docs)" "SCHEDULE"
    assert_no_file "$(__timer docs)"
}

test_enable_asks_for_a_missing_schedule_on_a_terminal() {
    __pair docs copy-push
    __env

    run_tty $'45m\n30m\ny\n' "$RCLONEX_REPO_DIR/rclonex" schedule enable docs

    assert_status 0
    assert_contains "$RUN_STDOUT" "45m does not divide an hour or a day evenly"
    assert_contains "$(cat "$(__timer docs)")" "OnCalendar=*-*-* *:00/30:00"
}

test_enable_refuses_bad_options_and_pairs() {
    __pair photos ""
    __pair docs copy-push
    __env

    rclonex_run schedule enable photos --schedule 15m -y
    assert_status 2
    assert_contains "$RUN_STDERR" "[photos] is a mount pair (no SYNC_MODE); only sync pairs run on a schedule"

    rclonex_run schedule enable docs --schedule 45m -y
    assert_status 2

    rclonex_run schedule enable docs --schedule 15m --random-delay 5min -y
    assert_status 2

    rclonex_run schedule enable nope --schedule 15m -y
    assert_status 2

    assert_no_mock_calls systemctl
}

test_enable_refuses_unmanaged_and_mount_units_and_old_systemd() {
    __pair docs copy-push
    __env
    mkdir -p "$RCLONEX_UNIT_DIR"

    printf '[Timer]\n' > "$(__timer docs)"
    rclonex_run schedule enable docs --schedule 15m -y
    assert_status 1
    assert_contains "$RUN_STDERR" "is not managed by rclonex"
    rm -f "$(__timer docs)"

    printf '# Managed by rclonex\n# Kind: mount\n' > "$(__service docs)"
    rclonex_run schedule enable docs --schedule 15m -y
    assert_status 1
    assert_contains "$RUN_STDERR" "[docs] has a mount service"
    rm -f "$(__service docs)"

    mock_reply systemctl 0 $'systemd 239 (239)\n'
    rclonex_run schedule enable docs --schedule 15m -y
    assert_status 1
    assert_contains "$RUN_STDERR" "systemd 239 is too old for schedules"
    assert_no_file "$(__timer docs)"
}

test_enable_refuses_a_missing_remote() {
    __pair docs copy-push
    mock_reply rclone.listremotes 0 $'other:\n'

    rclonex_run schedule enable docs --schedule 15m -y

    assert_status 1
    assert_contains "$RUN_STDERR" "remote 'od' not found"
}

test_re_enable_unchanged_writes_nothing_and_changed_restarts_an_active_timer() {
    __pair docs copy-push
    __env
    rclonex_run schedule enable docs --schedule 15m -y
    : > "$MOCK_LOG"

    rclonex_run schedule enable docs -y
    assert_status 0
    assert_not_contains "$(mock_calls systemctl)" "daemon-reload"
    assert_not_contains "$(mock_calls systemctl)" "restart"

    mock_reply systemctl.is-active 0 $'active\n'
    rclonex_run schedule enable docs --schedule 30m -y
    assert_status 0
    assert_contains "$(mock_calls systemctl)" "systemctl --user daemon-reload"
    assert_contains "$(mock_calls systemctl)" "systemctl --user restart rclonex-docs.timer"
}

test_failed_enable_points_to_the_journal() {
    __pair docs copy-push
    __env
    mock_reply systemctl.enable 1

    rclonex_run schedule enable docs --schedule 15m -y

    assert_status 1
    assert_contains "$RUN_STDERR" "enable --now rclonex-docs.timer failed"
    assert_contains "$RUN_STDERR" "journalctl --user -u rclonex-docs.service"
}

main() {
    harness_main
}

main "$@"
