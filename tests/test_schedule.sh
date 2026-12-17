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

test_enable_uses_rclonex_conf_defaults_without_copying_them() {
    __pair docs copy-push
    __env
    printf 'SCHEDULE_AC_POWER=true\nSCHEDULE_RANDOM_DELAY=2m\n' > "$RCLONEX_CONFIG_DIR/rclonex.conf"

    rclonex_run schedule enable docs --schedule 1h -y

    assert_status 0
    assert_not_contains "$(__pair_text docs)" "SCHEDULE_AC_POWER"
    assert_not_contains "$(__pair_text docs)" "SCHEDULE_RANDOM_DELAY"
    assert_contains "$(cat "$(__service docs)")" "ConditionACPower=true"
    assert_contains "$(cat "$(__timer docs)")" "RandomizedDelaySec=2m"
    assert_contains "$RUN_STDERR" "on AC power only, random delay 2m"

    rclonex_run schedule enable docs --random-delay 0 -y

    assert_status 0
    assert_contains "$(__pair_text docs)" 'SCHEDULE_RANDOM_DELAY="0"'
    assert_not_contains "$(cat "$(__timer docs)")" "RandomizedDelaySec"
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
    assert_contains "$RUN_STDERR" "rclonex log docs --last"
}

# --- disable and restart ---------------------------------------------------

# __enabled <pair> <mode> <schedule>: a pair with a schedule enabled.
__enabled() {
    __pair "$1" "$2" "SCHEDULE=$3"$'\n'
    rclonex_run schedule enable "$1" -y
    assert_status 0
    : > "$MOCK_LOG"
}

test_disable_removes_units_keeps_keys_and_the_template_while_others_remain() {
    __env
    __enabled docs copy-push 15m
    __enabled notes copy-push 1h

    rclonex_run schedule disable docs

    assert_status 0
    assert_contains "$(mock_calls systemctl)" "systemctl --user disable --now rclonex-docs.timer"
    assert_no_file "$(__timer docs)"
    assert_no_file "$(__service docs)"
    assert_file "$RCLONEX_UNIT_DIR/rclonex-notify@.service"
    assert_contains "$(__pair_text docs)" "SCHEDULE=15m"

    rclonex_run schedule disable notes

    assert_status 0
    assert_no_file "$RCLONEX_UNIT_DIR/rclonex-notify@.service"
}

test_disable_without_schedule_is_success() {
    __pair docs copy-push
    __env

    rclonex_run schedule disable docs

    assert_status 0
    assert_contains "$RUN_STDERR" "[docs] no schedule"
    assert_not_contains "$(mock_calls systemctl)" "disable"
}

test_disable_refuses_a_mount_service_and_unmanaged_units() {
    __env
    mkdir -p "$RCLONEX_UNIT_DIR"
    printf '# Managed by rclonex\n# Kind: mount\n' > "$(__service photos)"
    printf '[Timer]\n' > "$(__timer other)"

    rclonex_run schedule disable photos
    assert_status 1
    assert_contains "$RUN_STDERR" "[photos] has a service, not a schedule; run 'rclonex service disable photos'"
    assert_file "$(__service photos)"

    rclonex_run schedule disable other
    assert_status 1
    assert_contains "$RUN_STDERR" "is not managed by rclonex"
}

test_failed_disable_keeps_the_units() {
    __env
    __enabled docs copy-push 15m
    mock_reply systemctl.disable 1

    rclonex_run schedule disable docs

    assert_status 1
    assert_contains "$RUN_STDERR" "the units are kept"
    assert_file "$(__timer docs)"
}

test_disable_works_for_an_orphan_schedule() {
    __env
    __enabled docs copy-push 15m
    rm -f "$RCLONEX_CONFIG_DIR/pairs.d/docs.conf"

    rclonex_run schedule disable docs

    assert_status 0
    assert_no_file "$(__timer docs)"
}

test_restart_rebuilds_from_the_pair_file_and_restarts_the_timer() {
    __env
    __enabled docs copy-push 15m
    rclonex_run edit docs --set SCHEDULE=1h --set SCHEDULE_RANDOM_DELAY=30s
    assert_status 0
    : > "$MOCK_LOG"

    rclonex_run schedule restart docs

    assert_status 0
    assert_contains "$(cat "$(__timer docs)")" "OnCalendar=*-*-* 00/1:00:00"
    assert_contains "$(cat "$(__timer docs)")" "RandomizedDelaySec=30s"
    assert_contains "$(mock_calls systemctl)" "systemctl --user daemon-reload"
    assert_contains "$(mock_calls systemctl)" "systemctl --user restart rclonex-docs.timer"
    assert_not_contains "$(mock_calls systemctl)" "restart rclonex-docs.service"
    assert_contains "$RUN_STDERR" "[docs] schedule restarted"
}

test_restart_needs_an_enabled_schedule_and_a_schedule_key() {
    __env
    __pair docs copy-push $'SCHEDULE=15m\n'
    __pair bare copy-push

    rclonex_run schedule restart docs
    assert_status 1
    assert_contains "$RUN_STDERR" "[docs] has no schedule; run 'rclonex schedule enable docs'"

    rclonex_run schedule restart bare
    assert_status 2
    assert_contains "$RUN_STDERR" "[bare] has no SCHEDULE"
}

# --- ready and notify ------------------------------------------------------

test_ready_runs_when_the_remote_is_reachable() {
    __pair docs copy-push
    __env

    rclonex_run schedule ready docs

    assert_status 0
    assert_contains "$(mock_calls rclone)" "rclone lsf"
}

test_ready_skips_an_unreachable_configured_remote() {
    __pair docs copy-push
    __env
    mock_reply rclone.lsf 1

    rclonex_run schedule ready docs

    assert_status 1
    assert_contains "$RUN_STDERR" "[WARN] [docs] remote 'od' unreachable; skipping this run"
}

test_ready_skips_while_another_sync_holds_the_lock() {
    __pair docs copy-push
    __env
    mkdir -p "$RCLONEX_LOCK_DIR"
    printf '4242\n' > "$RCLONEX_LOCK_DIR/sync-docs.lock"

    (
        exec {fd}>>"$RCLONEX_LOCK_DIR/sync-docs.lock"
        flock -n "$fd"
        rclonex_run schedule ready docs
        printf '%s\n%s\n' "$RUN_STATUS" "$RUN_STDERR" > "$SANDBOX/out"
    )

    assert_eq 1 "$(head -n 1 "$SANDBOX/out")"
    assert_contains "$(cat "$SANDBOX/out")" "[docs] already syncing (PID 4242); skipping this run"

    rclonex_run schedule ready docs
    assert_status 0
}

test_ready_lets_other_problems_fail_in_sync() {
    __pair docs copy-push
    mock_reply rclone.listremotes 0 $'other:\n'

    rclonex_run schedule ready docs
    assert_status 0

    rclonex_run schedule ready nope
    assert_status 0
}

test_notify_uses_notify_send() {
    rclonex_run schedule notify rclonex-docs.service

    assert_status 0
    assert_mock_log "notify-send --app-name=rclonex rclonex:\\ sync\\ of\\ docs\\ failed See:\\ rclonex\\ log\\ docs\\ --last"
}

test_notify_for_an_unknown_unit_keeps_journalctl() {
    rclonex_run schedule notify other.service

    assert_status 0
    assert_mock_log "notify-send --app-name=rclonex rclonex:\\ sync\\ of\\ other\\ failed See:\\ journalctl\\ --user\\ -u\\ other.service"
}

test_notify_without_notify_send_logs_and_succeeds() {
    mock_missing notify-send

    rclonex_run schedule notify rclonex-docs.service

    assert_status 0
    assert_contains "$RUN_STDERR" "[WARN] rclonex: sync of docs failed. See: rclonex log docs --last"

    mock_reply notify-send 1
    rclonex_run schedule notify rclonex-docs.service
    assert_status 0
}

# --- status ----------------------------------------------------------------

test_status_without_schedules() {
    __pair docs copy-push

    rclonex_run schedule status

    assert_status 0
    assert_contains "$RUN_STDERR" "No rclonex schedules (see 'rclonex schedule enable')"
}

test_status_porcelain_lists_schedules_only() {
    __env
    __enabled docs copy-push 15m
    mkdir -p "$RCLONEX_UNIT_DIR"
    printf '# Managed by rclonex\n# Kind: mount\n' > "$(__service photos)"
    mock_reply systemctl.is-enabled 0 $'enabled\n'
    mock_reply systemctl.show 0 $'NextElapseUSecRealtime=Wed 2026-12-16 10:15:00 WIB\nLastTriggerUSec=Wed 2026-12-16 10:00:01 WIB\nActiveState=inactive\nResult=success\n'

    rclonex_run schedule status --porcelain

    assert_status 0
    assert_eq $'docs\tenabled\tWed 2026-12-16 10:15:00 WIB\tWed 2026-12-16 10:00:01 WIB\tsuccess\t15m\tok\tyes' "$RUN_STDOUT"
}

test_status_table_and_orphan() {
    __env
    __enabled docs copy-push 15m
    rm -f "$RCLONEX_CONFIG_DIR/pairs.d/docs.conf"

    rclonex_run schedule status docs

    assert_status 0
    assert_contains "$RUN_STDOUT" "PAIR"
    assert_contains "$RUN_STDOUT" "NEXT RUN"
    assert_contains "$RUN_STDOUT" "orphan"
}

main() {
    harness_main
}

main "$@"
