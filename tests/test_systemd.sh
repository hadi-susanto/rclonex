#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

__unit() {
    printf '%s\n' "$RCLONEX_UNIT_DIR/rclonex-$1.service"
}

test_dir_name_and_path() {
    use_lib systemd

    assert_eq "$RCLONEX_UNIT_DIR" "$(unit_dir)"
    assert_eq rclonex-docs.service "$(unit_name docs)"
    assert_eq "$RCLONEX_UNIT_DIR/rclonex-docs.service" "$(unit_path docs)"

    unset RCLONEX_UNIT_DIR
    assert_eq "$HOME/.config/systemd/user" "$(unit_dir)"
    export XDG_CONFIG_HOME="$SANDBOX/xdg"
    assert_eq "$SANDBOX/xdg/systemd/user" "$(unit_dir)"
}

# shellcheck disable=SC2016 # literal $ is the point of these cases
test_escape_arg() {
    use_lib systemd

    assert_eq "plain/path" "$(unit_escape_arg plain/path)"
    assert_eq '100%%' "$(unit_escape_arg '100%')"
    assert_eq '$$HOME' "$(unit_escape_arg '$HOME')"
    assert_eq '"/my dir/rclonex"' "$(unit_escape_arg '/my dir/rclonex')"
    assert_eq '"a\"b"' "$(unit_escape_arg 'a"b')"
    assert_eq '"a\\b"' "$(unit_escape_arg 'a\b')"
    assert_eq '"a;b"' "$(unit_escape_arg 'a;b')"
    assert_eq "\"it's\"" "$(unit_escape_arg "it's")"
    assert_eq '"/x %% $$y/r"' "$(unit_escape_arg '/x % $y/r')"
}

test_write_new_unit_matches_template_and_reloads() {
    local -a argv=("/opt/my rclonex/rclonex" mount --foreground docs)
    local changed=""

    use_lib systemd

    unit_write docs argv changed

    assert_eq 1 "$changed"
    assert_eq '# Managed by rclonex
# Kind: mount
[Unit]
Description=rclonex mount: docs

[Service]
Type=notify
ExecStart="/opt/my rclonex/rclonex" mount --foreground docs
Restart=on-failure
RestartSec=10s

[Install]
WantedBy=default.target' "$(cat "$(__unit docs)")"
    assert_eq "644" "$(stat -c %a "$(__unit docs)")"
    assert_mock_log "systemctl --user daemon-reload"
    assert_eq "rclonex-docs.service" "$(ls -A "$RCLONEX_UNIT_DIR")" "temp file left behind"
}

test_write_unchanged_unit_does_nothing() {
    local -a argv=(/r/rclonex mount --foreground docs)
    local changed=""

    use_lib systemd
    unit_write docs argv
    : > "$MOCK_LOG"

    unit_write docs argv changed

    assert_eq 0 "$changed"
    assert_no_mock_calls
}

test_write_changed_managed_unit_replaces_it() {
    local -a argv=(/r/rclonex mount --foreground docs)
    local changed=""

    use_lib systemd
    unit_write docs argv
    argv[0]=/moved/rclonex

    unit_write docs argv changed

    assert_eq 1 "$changed"
    assert_contains "$(cat "$(__unit docs)")" "ExecStart=/moved/rclonex mount"
    assert_eq "rclonex-docs.service" "$(ls -A "$RCLONEX_UNIT_DIR")"
}

test_unmanaged_unit_is_never_touched() {
    local -a argv=(/r/rclonex mount --foreground docs)

    use_lib systemd
    mkdir -p "$RCLONEX_UNIT_DIR"
    printf '[Unit]\nDescription=mine\n' > "$(__unit docs)"

    run_cmd unit_write docs argv
    assert_status 1
    assert_contains "$RUN_STDERR" "not managed by rclonex"

    run_cmd unit_remove docs
    assert_status 1

    assert_eq $'[Unit]\nDescription=mine' "$(cat "$(__unit docs)")"
    assert_no_mock_calls
}

test_remove_managed_unit_reloads() {
    local -a argv=(/r/rclonex mount --foreground docs)

    use_lib systemd
    unit_write docs argv
    : > "$MOCK_LOG"

    unit_remove docs

    assert_no_file "$(__unit docs)"
    assert_mock_log "systemctl --user daemon-reload"
}

test_state_and_active() {
    local -A state=()
    local -a argv=(/r/rclonex mount --foreground docs)

    use_lib systemd

    unit_state docs state
    assert_eq "- -" "${state[ENABLED]} ${state[ACTIVE]}"
    assert_no_mock_calls

    unit_write docs argv
    mock_reply systemctl.is-enabled 1 $'disabled\n'
    mock_reply systemctl.is-active 3 $'inactive\n'
    unit_state docs state
    assert_eq "disabled inactive" "${state[ENABLED]} ${state[ACTIVE]}"

    run_cmd unit_is_active docs
    assert_status 1

    mock_reply systemctl.is-active 0 $'activating\n'
    unit_is_active docs
}

test_enable_disable_restart_commands() {
    use_lib systemd

    unit_enable_now docs
    unit_disable_now docs
    unit_restart docs

    assert_mock_log \
        "systemctl --user enable --now rclonex-docs.service" \
        "systemctl --user disable --now rclonex-docs.service" \
        "systemctl --user restart rclonex-docs.service"
}

test_is_self_reads_the_cgroup_file() {
    use_lib systemd
    export RCLONEX_CGROUP_FILE="$SANDBOX/cgroup"

    printf '0::/user.slice/user-1000.slice/user@1000.service/app.slice/rclonex-docs.service\n' > "$RCLONEX_CGROUP_FILE"
    unit_is_self docs

    run_cmd unit_is_self doc
    assert_status 1

    rm "$RCLONEX_CGROUP_FILE"
    run_cmd unit_is_self docs
    assert_status 1
}

test_list_files_and_pair_name() {
    local -a files=()

    use_lib systemd
    mkdir -p "$RCLONEX_UNIT_DIR"
    touch "$(__unit b)" "$(__unit a)" "$RCLONEX_UNIT_DIR/other.service"

    unit_list_files files

    assert_eq "$(__unit a) $(__unit b)" "${files[*]}"
    assert_eq a "$(unit_pair_name "$(__unit a)")"
}

test_name_and_path_take_a_suffix() {
    use_lib systemd

    assert_eq "rclonex-docs.timer" "$(unit_name docs timer)"
    assert_eq "$RCLONEX_UNIT_DIR/rclonex-docs.timer" "$(unit_path docs timer)"
    assert_eq "docs" "$(unit_pair_name "$RCLONEX_UNIT_DIR/rclonex-docs.timer")"
}

test_kind_reads_the_second_line_and_defaults_to_mount() {
    use_lib systemd
    mkdir -p "$RCLONEX_UNIT_DIR"
    printf '# Managed by rclonex\n# Kind: schedule\n' > "$(__unit a)"
    printf '# Managed by rclonex\n# Kind: notify\n' > "$(__unit b)"
    printf '# Managed by rclonex\n# Kind: mount\n' > "$(__unit c)"
    printf '# Managed by rclonex\n[Unit]\n' > "$(__unit d)"

    assert_eq schedule "$(unit_kind "$(__unit a)")"
    assert_eq notify "$(unit_kind "$(__unit b)")"
    assert_eq mount "$(unit_kind "$(__unit c)")"
    assert_eq mount "$(unit_kind "$(__unit d)")"
    assert_eq mount "$(unit_kind "$(__unit missing)")"
}

test_list_files_filters_kinds_and_skips_templates() {
    local -a files=()

    use_lib systemd
    mkdir -p "$RCLONEX_UNIT_DIR"
    printf '# Managed by rclonex\n# Kind: mount\n' > "$(__unit photos)"
    printf '# Managed by rclonex\n' > "$(__unit old)"
    printf '# Managed by rclonex\n# Kind: schedule\n' > "$(__unit docs)"
    printf '# Managed by rclonex\n# Kind: schedule\n' > "$RCLONEX_UNIT_DIR/rclonex-docs.timer"
    printf '# Managed by rclonex\n# Kind: notify\n' > "$RCLONEX_UNIT_DIR/rclonex-notify@.service"
    # A timer without a kind line is not a schedule rclonex wrote.
    printf '[Timer]\nOnCalendar=daily\n' > "$RCLONEX_UNIT_DIR/rclonex-mine.timer"

    unit_list_files files
    assert_eq "$(__unit docs) $(__unit old) $(__unit photos)" "${files[*]}"

    unit_list_files files mount
    assert_eq "$(__unit old) $(__unit photos)" "${files[*]}"

    unit_list_files files schedule
    assert_eq "$RCLONEX_UNIT_DIR/rclonex-docs.timer" "${files[*]}"
}

test_mount_active_needs_an_active_mount_unit() {
    use_lib systemd
    mkdir -p "$RCLONEX_UNIT_DIR"
    mock_reply systemctl.is-active 0 $'active\n'

    run_cmd unit_mount_active docs
    assert_status 1

    printf '# Managed by rclonex\n# Kind: schedule\n' > "$(__unit docs)"
    run_cmd unit_mount_active docs
    assert_status 1

    printf '# Managed by rclonex\n' > "$(__unit docs)"
    run_cmd unit_mount_active docs
    assert_status 0

    mock_reply systemctl.is-active 3 $'inactive\n'
    run_cmd unit_mount_active docs
    assert_status 1
}

# shellcheck disable=SC2016,SC2034 # literal $; argv is read by name
test_exec_path_undoes_escapes() {
    local -a argv=('/opt/50% $x dir/rclonex' mount --foreground docs)
    local path=""

    use_lib systemd
    unit_write docs argv

    unit_exec_path "$(__unit docs)" path

    assert_eq '/opt/50% $x dir/rclonex' "$path"

    argv=(/plain/rclonex mount --foreground docs)
    unit_write docs argv
    unit_exec_path "$(__unit docs)" path
    assert_eq /plain/rclonex "$path"
}

test_manager_env_and_availability() {
    local value="unchanged"

    use_lib systemd
    mock_reply systemctl.show-environment 0 $'HOME=/h\nPATH=/usr/bin:/bin\n'

    unit_manager_available
    unit_manager_env PATH value
    assert_eq /usr/bin:/bin "$value"

    unit_manager_env RCLONE_CONFIG value
    assert_eq "" "$value"

    mock_reply systemctl.show-environment 1
    run_cmd unit_manager_available
    assert_status 1
    run_cmd unit_manager_env PATH value
    assert_status 1
}

test_linger() {
    use_lib systemd
    export USER=tester

    mock_reply loginctl 0 $'yes\n'
    linger_enabled
    assert_mock_log "loginctl show-user tester --property=Linger --value"

    mock_reply loginctl 0 $'no\n'
    run_cmd linger_enabled
    assert_status 1
}

test_write_schedule_writes_service_timer_and_template() {
    local changed=""

    use_lib systemd

    unit_write_schedule docs "/opt/my rclonex/rclonex" "*-*-* *:00/15:00" "" "" changed

    assert_eq 1 "$changed"
    assert_eq '# Managed by rclonex
# Kind: schedule
[Unit]
Description=rclonex sync: docs
OnFailure=rclonex-notify@%n.service

[Service]
Type=oneshot
ExecCondition="/opt/my rclonex/rclonex" schedule ready docs
ExecStart="/opt/my rclonex/rclonex" sync docs -y
SuccessExitStatus=130 143
KillMode=mixed' "$(cat "$(__unit docs)")"
    assert_eq '# Managed by rclonex
# Kind: schedule
[Unit]
Description=rclonex schedule: docs

[Timer]
OnCalendar=*-*-* *:00/15:00
Persistent=true

[Install]
WantedBy=timers.target' "$(cat "$RCLONEX_UNIT_DIR/rclonex-docs.timer")"
    assert_eq '# Managed by rclonex
# Kind: notify
[Unit]
Description=rclonex failure notice: %i

[Service]
Type=oneshot
ExecStart="/opt/my rclonex/rclonex" schedule notify %i' "$(cat "$RCLONEX_UNIT_DIR/rclonex-notify@.service")"
    assert_mock_log "systemctl --user daemon-reload"
}

test_write_schedule_adds_ac_power_and_random_delay_only_when_set() {
    use_lib systemd

    unit_write_schedule docs /r/rclonex daily true 2m

    assert_contains "$(cat "$(__unit docs)")" $'OnFailure=rclonex-notify@%n.service\nConditionACPower=true\n'
    assert_contains "$(cat "$RCLONEX_UNIT_DIR/rclonex-docs.timer")" $'Persistent=true\nRandomizedDelaySec=2m\n'

    unit_write_schedule docs /r/rclonex daily false ""

    assert_not_contains "$(cat "$(__unit docs)")" "ConditionACPower"
    assert_not_contains "$(cat "$RCLONEX_UNIT_DIR/rclonex-docs.timer")" "RandomizedDelaySec"

    unit_write_schedule docs /r/rclonex daily false 2m
    unit_write_schedule docs /r/rclonex daily false 0

    assert_not_contains "$(cat "$RCLONEX_UNIT_DIR/rclonex-docs.timer")" "RandomizedDelaySec"
}

test_write_schedule_unchanged_writes_and_reloads_nothing() {
    local changed=""

    use_lib systemd
    unit_write_schedule docs /r/rclonex daily "" ""
    : > "$MOCK_LOG"

    unit_write_schedule docs /r/rclonex daily "" "" changed

    assert_eq 0 "$changed"
    assert_no_mock_calls systemctl
    unit_schedule_matches docs /r/rclonex daily "" ""
    run_cmd unit_schedule_matches docs /r/rclonex hourly "" ""
    assert_status 1
}

test_write_schedule_never_touches_an_unmanaged_timer() {
    use_lib systemd
    mkdir -p "$RCLONEX_UNIT_DIR"
    printf '[Timer]\n' > "$RCLONEX_UNIT_DIR/rclonex-docs.timer"

    run_cmd unit_write_schedule docs /r/rclonex daily "" ""

    assert_status 1
    assert_contains "$RUN_STDERR" "rclonex-docs.timer exists and is not managed by rclonex"
    assert_eq "[Timer]" "$(cat "$RCLONEX_UNIT_DIR/rclonex-docs.timer")"
}

test_remove_timer_and_notify_template() {
    use_lib systemd
    unit_write_schedule docs /r/rclonex daily "" ""

    unit_remove docs timer
    unit_remove_notify

    assert_no_file "$RCLONEX_UNIT_DIR/rclonex-docs.timer"
    assert_no_file "$RCLONEX_UNIT_DIR/rclonex-notify@.service"
    assert_file "$(__unit docs)"
}

test_timer_commands_take_the_suffix() {
    use_lib systemd

    unit_enable_now docs timer
    unit_restart docs timer
    unit_disable_now docs timer

    assert_mock_log \
        "systemctl --user enable --now rclonex-docs.timer" \
        "systemctl --user restart rclonex-docs.timer" \
        "systemctl --user disable --now rclonex-docs.timer"
}

test_timer_info_reads_times_and_result() {
    local -A info=()

    use_lib systemd
    mock_reply systemctl.show 0 $'NextElapseUSecRealtime=Wed 2026-12-16 10:15:00 WIB\nLastTriggerUSec=Wed 2026-12-16 10:00:01 WIB\nActiveState=inactive\nResult=exit-code\n'

    unit_timer_info docs info

    assert_eq "Wed 2026-12-16 10:15:00 WIB" "${info[NEXT]}"
    assert_eq "Wed 2026-12-16 10:00:01 WIB" "${info[LAST]}"
    assert_eq "exit-code" "${info[RESULT]}"

    mock_reply systemctl.show 0 $'NextElapseUSecRealtime=\nLastTriggerUSec=\nActiveState=activating\nResult=success\n'
    unit_timer_info docs info
    assert_eq "- - running" "${info[NEXT]} ${info[LAST]} ${info[RESULT]}"

    mock_reply systemctl.show 0 $'LastTriggerUSec=\nActiveState=inactive\nResult=success\n'
    unit_timer_info docs info
    assert_eq "-" "${info[RESULT]}" "never ran"
}

test_systemd_version() {
    local version=""

    use_lib systemd
    mock_reply systemctl 0 $'systemd 239 (239-58.el8)\n+PAM +AUDIT\n'

    unit_systemd_version version
    assert_eq 239 "$version"

    mock_reply systemctl 0 ""
    unit_systemd_version version
    assert_eq "" "$version"
}

test_last_invocation_reads_the_newest_id() {
    local id=""
    local old=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
    local process=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
    local manager=cccccccccccccccccccccccccccccccc

    use_lib systemd

    mock_reply journalctl.rclonex-docs.service 0 \
        "__CURSOR=s1"$'\n'"_SYSTEMD_INVOCATION_ID=$old"$'\n\n'"__CURSOR=s2"$'\n'"_SYSTEMD_INVOCATION_ID=$process"$'\n'
    unit_last_invocation docs id
    assert_eq "$process" "$id"
    assert_mock_log "journalctl --user -u rclonex-docs.service -n 20 -o export --output-fields=_SYSTEMD_INVOCATION_ID\\,USER_INVOCATION_ID --no-pager"

    # A manager line: USER_INVOCATION_ID wins over the manager's own ID.
    mock_reply journalctl.rclonex-docs.service 0 \
        "__CURSOR=s1"$'\n'"_SYSTEMD_INVOCATION_ID=$old"$'\n'"USER_INVOCATION_ID=$manager"$'\n'
    unit_last_invocation docs id
    assert_eq "$manager" "$id"

    # The newest entry has no ID: the one before it is used.
    mock_reply journalctl.rclonex-docs.service 0 \
        "__CURSOR=s1"$'\n'"USER_INVOCATION_ID=$manager"$'\n\n'"__CURSOR=s2"$'\n'"MESSAGE=x"$'\n'
    unit_last_invocation docs id
    assert_eq "$manager" "$id"
}

test_last_invocation_statuses() {
    local id="unchanged"

    use_lib systemd

    run_cmd unit_last_invocation docs id
    assert_status 2

    mock_reply journalctl.rclonex-docs.service 0 $'__CURSOR=s1\n_SYSTEMD_INVOCATION_ID=not-hex\n\n__CURSOR=s2\n'
    run_cmd unit_last_invocation docs id
    assert_status 3

    mock_reply journalctl.rclonex-docs.service 1
    run_cmd unit_last_invocation docs id
    assert_status 1
    assert_eq unchanged "$id"
}

test_journal_hint_points_to_log() {
    use_lib systemd

    run_cmd unit_journal_hint docs
    assert_eq "[INFO] [docs] see 'rclonex log docs --last' for details" "$RUN_STDERR"
}

main() {
    harness_main
}

main "$@"
