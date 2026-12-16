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

main() {
    harness_main
}

main "$@"
