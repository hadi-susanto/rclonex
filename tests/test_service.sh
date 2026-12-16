#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# __pair <id> [extra lines]: a mount pair on od:<id> with LOCAL $SANDBOX/<id>.
__pair() {
    mkdir -p "$RCLONEX_CONFIG_DIR/pairs.d"
    printf 'REMOTE=od:%s\nLOCAL=%s\n%s' "$1" "$SANDBOX/$1" "${2:-}" > "$RCLONEX_CONFIG_DIR/pairs.d/$1.conf"
}

__unit() {
    printf '%s\n' "$RCLONEX_UNIT_DIR/rclonex-$1.service"
}

# A healthy environment: remote od exists, the manager's PATH has the mocks,
# linger is on.
__env() {
    mock_reply rclone.listremotes 0 $'od:\n'
    mock_reply systemctl.show-environment 0 "PATH=$SANDBOX/bin:/usr/bin:/bin"$'\n'
    mock_reply loginctl 0 $'yes\n'
}

__expected_unit() {
    printf '%s\n' \
        "# Managed by rclonex" \
        "# Kind: mount" \
        "[Unit]" \
        "Description=rclonex mount: $1" \
        "" \
        "[Service]" \
        "Type=notify" \
        "ExecStart=$2 mount --foreground $1" \
        "Restart=on-failure" \
        "RestartSec=10s" \
        "" \
        "[Install]" \
        "WantedBy=default.target"
}

test_enable_writes_the_unit_and_starts_it() {
    __pair photos
    __env

    rclonex_run service enable photos

    assert_status 0
    assert_eq "$(__expected_unit photos "$RCLONEX_REPO_DIR/rclonex")" "$(cat "$(__unit photos)")"
    assert_eq "systemctl --user show-environment
systemctl --user is-active rclonex-photos.service
systemctl --user daemon-reload
systemctl --user enable --now rclonex-photos.service
systemctl --user show-environment" "$(mock_calls systemctl)"
    assert_contains "$RUN_STDERR" "[ OK ] [photos] service enabled"
    assert_contains "$RUN_STDERR" "Created mount point $SANDBOX/photos"
    assert_not_contains "$RUN_STDERR" "WARN"
}

test_exec_start_is_escaped_for_an_unusual_root() {
    local root="$SANDBOX/my 100% \$root"

    __pair photos
    __env
    mkdir -p "$root"
    cp -R "$RCLONEX_REPO_DIR/rclonex" "$RCLONEX_REPO_DIR/cmd" "$RCLONEX_REPO_DIR/lib" "$root/"

    run_cmd "$root/rclonex" service enable photos

    assert_status 0
    assert_contains "$(cat "$(__unit photos)")" "ExecStart=\"$SANDBOX/my 100%% \$\$root/rclonex\" mount --foreground photos"
}

test_linger_off_prints_the_hint_and_never_runs_it() {
    __pair photos
    __env
    mock_reply loginctl 0 $'no\n'

    rclonex_run service enable photos

    assert_status 0
    assert_contains "$RUN_STDERR" "Linger is off"
    # shellcheck disable=SC2016 # the literal $USER hint is expected
    assert_contains "$RUN_STDERR" 'loginctl enable-linger "$USER"'
    assert_not_contains "$(mock_calls loginctl)" "enable-linger"
}

test_rclone_outside_manager_path_warns() {
    __pair photos
    __env
    mock_reply systemctl.show-environment 0 $'PATH=/usr/bin:/bin\n'

    rclonex_run service enable photos

    assert_status 0
    assert_contains "$RUN_STDERR" "rclone is in $SANDBOX/bin, which is not on the systemd user manager's PATH"
}

test_rclone_config_missing_in_manager_warns() {
    __pair photos
    __env
    export RCLONE_CONFIG="$SANDBOX/rclone.conf"

    rclonex_run service enable photos

    assert_status 0
    assert_contains "$RUN_STDERR" "RCLONE_CONFIG is set in this shell but not for the systemd user manager"
    assert_contains "$RUN_STDERR" "RCLONE_CONFIG=$SANDBOX/rclone.conf in ~/.config/environment.d/rclone.conf"
}

test_sync_pair_is_refused() {
    __pair docs $'SYNC_MODE=push\n'
    __env

    rclonex_run service enable docs

    assert_status 2
    assert_contains "$RUN_STDERR" "only mount pairs run as services"
    assert_no_file "$(__unit docs)"
}

test_manual_mount_and_non_empty_local_are_refused() {
    __pair photos
    __env
    mock_reply mountpoint 0

    rclonex_run service enable photos
    assert_status 1
    assert_contains "$RUN_STDERR" "is mounted manually; run 'rclonex unmount photos' first"

    mock_reply mountpoint 1
    mkdir -p "$SANDBOX/photos"
    touch "$SANDBOX/photos/file"
    rclonex_run service enable photos
    assert_status 1
    assert_contains "$RUN_STDERR" "is not empty"
    assert_no_file "$(__unit photos)"
}

test_missing_remote_is_refused() {
    __pair photos
    __env
    mock_reply rclone.listremotes 0 $'other:\n'

    rclonex_run service enable photos

    assert_status 1
    assert_contains "$RUN_STDERR" "remote 'od' not found"
    assert_no_file "$(__unit photos)"
}

test_failed_enable_points_to_the_journal() {
    __pair photos
    __env
    mock_reply systemctl.enable 1

    rclonex_run service enable photos

    assert_status 1
    assert_contains "$RUN_STDERR" "journalctl --user -u rclonex-photos.service"
}

test_re_enable_unchanged_active_unit_writes_nothing() {
    __pair photos
    __env
    rclonex_run service enable photos
    mock_reply systemctl.is-active 0 $'active\n'
    mock_reply mountpoint 0
    : > "$MOCK_LOG"

    rclonex_run service enable photos

    assert_status 0
    assert_not_contains "$(mock_calls systemctl)" "daemon-reload"
    assert_not_contains "$(mock_calls systemctl)" "restart"
    assert_not_contains "$RUN_STDERR" "service restart"
}

test_re_enable_changed_active_unit_warns_and_never_restarts() {
    __pair photos
    __env
    rclonex_run service enable photos
    sed -i 's|^ExecStart=.*|ExecStart=/old/place/rclonex mount --foreground photos|' "$(__unit photos)"
    mock_reply systemctl.is-active 0 $'active\n'
    mock_reply mountpoint 0
    : > "$MOCK_LOG"

    rclonex_run service enable photos

    assert_status 0
    assert_contains "$(cat "$(__unit photos)")" "ExecStart=$RCLONEX_REPO_DIR/rclonex mount"
    assert_contains "$(mock_calls systemctl)" "daemon-reload"
    assert_not_contains "$(mock_calls systemctl)" "restart"
    assert_contains "$RUN_STDERR" "run 'rclonex service restart photos' to apply it"
}

test_unmanaged_unit_is_never_touched() {
    __pair photos
    __env
    mkdir -p "$RCLONEX_UNIT_DIR"
    printf '[Unit]\nDescription=mine\n' > "$(__unit photos)"

    rclonex_run service enable photos
    assert_status 1
    assert_contains "$RUN_STDERR" "not managed by rclonex"

    rclonex_run service disable photos
    assert_status 1

    assert_eq $'[Unit]\nDescription=mine' "$(cat "$(__unit photos)")"
    assert_not_contains "$(mock_calls systemctl)" "disable"
    assert_not_contains "$(mock_calls systemctl)" "enable --now"
}

test_disable_stops_and_removes_the_unit() {
    __pair photos
    __env
    rclonex_run service enable photos
    : > "$MOCK_LOG"

    rclonex_run service disable photos

    assert_status 0
    assert_no_file "$(__unit photos)"
    assert_eq "systemctl --user show-environment
systemctl --user disable --now rclonex-photos.service
systemctl --user daemon-reload" "$(mock_calls systemctl)"
}

test_disable_cleans_up_an_orphan_unit() {
    __pair photos
    __env
    rclonex_run service enable photos
    rm "$RCLONEX_CONFIG_DIR/pairs.d/photos.conf"

    rclonex_run service disable photos

    assert_status 0
    assert_no_file "$(__unit photos)"
}

test_failed_stop_keeps_the_unit() {
    __pair photos
    __env
    rclonex_run service enable photos
    mock_reply systemctl.disable 1

    rclonex_run service disable photos

    assert_status 1
    assert_file "$(__unit photos)"
    assert_contains "$RUN_STDERR" "the unit is kept"
    assert_contains "$RUN_STDERR" "journalctl --user -u rclonex-photos.service"
}

test_disable_without_unit_is_success() {
    __env

    rclonex_run service disable photos

    assert_status 0
    assert_contains "$RUN_STDERR" "[photos] service not enabled"
}

test_restart() {
    __pair photos
    __env

    rclonex_run service restart photos
    assert_status 1
    assert_contains "$RUN_STDERR" "has no rclonex service"

    rclonex_run service enable photos
    : > "$MOCK_LOG"
    rclonex_run service restart photos
    assert_status 0
    assert_contains "$(mock_calls systemctl)" "systemctl --user restart rclonex-photos.service"

    mock_reply systemctl.restart 1
    rclonex_run service restart photos
    assert_status 1
    assert_contains "$RUN_STDERR" "journalctl --user -u rclonex-photos.service"
}

test_restart_refuses_a_pair_that_became_invalid() {
    __pair photos
    __env
    rclonex_run service enable photos
    printf 'REMOTE=od:photos\n' > "$RCLONEX_CONFIG_DIR/pairs.d/photos.conf"

    rclonex_run service restart photos

    assert_status 2
    assert_not_contains "$(mock_calls systemctl)" "restart"
}

test_status_table_and_porcelain() {
    __pair a
    __pair b
    __env
    rclonex_run service enable a
    rclonex_run service enable b
    rm "$RCLONEX_CONFIG_DIR/pairs.d/b.conf"
    printf '[Unit]\n' > "$(__unit c)"
    mock_reply systemctl.is-enabled 0 $'enabled\n'
    mock_reply systemctl.is-active 0 $'active\n'

    rclonex_run service status

    assert_status 0
    assert_eq "PAIR  ENABLED  ACTIVE  PAIR FILE  MANAGED
a     enabled  active  ok         yes
b     enabled  active  orphan     yes
c     enabled  active  orphan     no" "$RUN_STDOUT"

    rclonex_run service status a --porcelain
    assert_eq "a"$'\t'"enabled"$'\t'"active"$'\t'"ok"$'\t'"yes" "$RUN_STDOUT"
}

test_status_without_units() {
    __env

    rclonex_run service status

    assert_status 0
    assert_eq "" "$RUN_STDOUT"
    assert_contains "$RUN_STDERR" "No rclonex services"
}

test_unreachable_manager_fails() {
    __pair photos
    __env
    mock_reply systemctl.show-environment 1

    rclonex_run service enable photos

    assert_status 1
    assert_contains "$RUN_STDERR" "Cannot reach the systemd user manager"
    assert_no_file "$(__unit photos)"
}

test_usage_errors() {
    __pair photos

    rclonex_run service
    assert_status 2

    rclonex_run service enable disable
    assert_status 2
    assert_contains "$RUN_STDERR" "Only one action is allowed"

    rclonex_run service start photos
    assert_status 2

    rclonex_run service enable
    assert_status 2

    rclonex_run service enable photos --porcelain
    assert_status 2

    rclonex_run service enable nope
    assert_status 2

    rclonex_run service disable "bad id"
    assert_status 2

    assert_no_mock_calls systemctl
}

test_help_forms() {
    local args

    for args in "--help" "-h" "enable --help" "status -h" "disable photos --help" "restart -h"; do
        # shellcheck disable=SC2086 # split the forms on purpose
        rclonex_run service $args
        assert_status 0
        assert_contains "$RUN_STDOUT" "Usage: rclonex service enable|disable|restart <pair>"
    done

    assert_no_mock_calls systemctl
}

test_options_may_come_before_the_action() {
    __pair a
    __env
    rclonex_run service enable a

    rclonex_run service --porcelain status

    assert_status 0
    assert_contains "$RUN_STDOUT" $'a\t'
}

test_a_pair_named_like_an_action_goes_after_double_dash() {
    __pair status
    __env

    rclonex_run service enable -- status

    assert_status 0
    assert_file "$(__unit status)"
}

test_each_action_accepts_only_its_options() {
    __pair photos

    rclonex_run service enable photos --porcelain
    assert_status 2
    assert_contains "$RUN_STDERR" "Unknown option: --porcelain"

    rclonex_run service status a b
    assert_status 2
    assert_contains "$RUN_STDERR" "service status takes at most one pair"

    rclonex_run service restart
    assert_status 2
    assert_contains "$RUN_STDERR" "service restart takes one pair"

    assert_no_mock_calls systemctl
}

test_enable_clears_a_stale_local() {
    __pair photos
    __env
    mock_stale_mount "$SANDBOX/photos"

    rclonex_run service enable photos

    assert_status 0
    assert_eq "fusermount3 -u $SANDBOX/photos" "$(mock_calls fusermount3)"
    assert_file "$(__unit photos)"
}

test_disable_and_restart_refuse_a_schedule_unit() {
    __env
    __pair docs
    mkdir -p "$RCLONEX_UNIT_DIR"
    printf '# Managed by rclonex\n# Kind: schedule\n' > "$(__unit docs)"

    rclonex_run service disable docs
    assert_status 1
    assert_contains "$RUN_STDERR" "[docs] has a schedule, not a service; run 'rclonex schedule disable docs'"

    rclonex_run service restart docs
    assert_status 1
    assert_contains "$RUN_STDERR" "run 'rclonex schedule restart docs'"

    assert_file "$(__unit docs)"
    assert_not_contains "$(mock_calls systemctl)" "disable --now"
}

test_status_lists_mount_units_only() {
    __env
    mkdir -p "$RCLONEX_UNIT_DIR"
    printf '# Managed by rclonex\n# Kind: schedule\n' > "$(__unit docs)"

    rclonex_run service status --porcelain

    assert_status 0
    assert_eq "" "$RUN_STDOUT"
    assert_contains "$RUN_STDERR" "No rclonex services"

    rclonex_run service status docs --porcelain
    assert_eq "" "$RUN_STDOUT"
}

main() {
    harness_main
}

main "$@"
