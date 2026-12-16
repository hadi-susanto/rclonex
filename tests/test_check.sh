#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# __put <file name> <content> in pairs.d.
__put() {
    mkdir -p "$RCLONEX_CONFIG_DIR/pairs.d"
    printf '%s' "$2" > "$RCLONEX_CONFIG_DIR/pairs.d/$1"
}

# A healthy pair "docs" on remote od: with an existing LOCAL.
__healthy() {
    mkdir -p "$SANDBOX/docs"
    __put docs.conf "REMOTE=od:Docs"$'\n'"LOCAL=$SANDBOX/docs"$'\n'"SYNC_MODE=bisync"$'\n'
    mock_reply rclone.version 0 $'rclone v1.68.2\n- os/version: test\n'
    mock_reply rclone.listremotes 0 $'od:\n'
    mock_reply loginctl 0 $'yes\n'
}

test_all_ok_exits_zero() {
    __healthy

    rclonex_run check

    assert_status 0
    assert_eq "OK    rclone 1.68.2
OK    fusermount3
OK    mountpoint
OK    flock
OK    docs: pair file
OK    docs: remote 'od' configured
OK    docs: remote 'od' reachable
OK    docs: LOCAL $SANDBOX/docs
OK    systemd user manager
OK    linger enabled (services start at boot)" "$RUN_STDOUT"
    assert_contains "$RUN_STDERR" "10 OK, 0 WARN, 0 FAIL"
}

test_missing_rclone_fails_and_skips_remote_checks() {
    __healthy
    mock_missing rclone

    rclonex_run check

    assert_status 1
    assert_contains "$RUN_STDOUT" "FAIL  rclone not found on PATH"
    assert_contains "$RUN_STDOUT" "SKIP  docs: remote 'od' (rclone not found)"
    assert_contains "$RUN_STDERR" "1 FAIL"
}

test_unknown_version_is_a_warning() {
    __healthy
    mock_reply rclone.version 0 "weird"

    rclonex_run check

    assert_status 0
    assert_contains "$RUN_STDOUT" "WARN  rclone (unknown version)"
}

test_missing_remote_fails() {
    __healthy
    mock_reply rclone.listremotes 0 $'other:\n'

    rclonex_run check

    assert_status 1
    assert_contains "$RUN_STDOUT" "FAIL  docs: remote 'od' not found in rclone listremotes"
    assert_eq "" "$(mock_calls rclone | grep lsf || true)" "lsf ran for a missing remote"
}

test_listing_failure_fails_once_and_skips_each_pair() {
    __healthy
    __put other.conf "REMOTE=od:Other"$'\n'"LOCAL=$SANDBOX/docs"$'\n'
    mock_reply rclone.listremotes 1

    rclonex_run check

    assert_status 1
    assert_eq 1 "$(grep -c "FAIL  rclone listremotes failed" <<< "$RUN_STDOUT")"
    assert_contains "$RUN_STDOUT" "SKIP  docs: remote 'od' (cannot list remotes)"
    assert_contains "$RUN_STDOUT" "SKIP  other: remote 'od' (cannot list remotes)"
}

test_unreachable_remote_fails() {
    __healthy
    mock_reply rclone.lsf 1

    rclonex_run check

    assert_status 1
    assert_contains "$RUN_STDOUT" "FAIL  docs: remote 'od' unreachable"
}

test_offline_makes_no_lsf_call() {
    __healthy

    rclonex_run check --offline

    assert_status 0
    assert_contains "$RUN_STDOUT" "SKIP  docs: reachability (--offline)"
    assert_not_contains "$(mock_calls rclone)" "lsf"
}

test_listremotes_runs_once_for_many_pairs() {
    __healthy
    __put b.conf "REMOTE=od:B"$'\n'"LOCAL=$SANDBOX/docs"$'\n'
    __put c.conf "REMOTE=od:C"$'\n'"LOCAL=$SANDBOX/docs"$'\n'

    rclonex_run check --offline

    assert_status 0
    assert_eq 1 "$(mock_calls rclone | grep -c listremotes)"
}

test_bad_pair_file_fails_with_file_and_line() {
    __healthy
    __put bad.conf $'REMOTE=od:\nnot a line\n'

    rclonex_run check

    assert_status 1
    assert_contains "$RUN_STDOUT" "FAIL  bad: pair file is invalid (see errors above)"
    assert_contains "$RUN_STDERR" "bad.conf:2:"
    assert_contains "$RUN_STDOUT" "OK    docs: pair file"
}

test_invalid_global_config_fails() {
    __healthy
    printf 'MOUNT_CACHE_MODE=all\n' > "$RCLONEX_CONFIG_DIR/rclonex.conf"

    rclonex_run check docs

    assert_status 1
    assert_contains "$RUN_STDOUT" "FAIL  rclonex.conf is invalid"
    assert_contains "$RUN_STDERR" "rclonex.conf: MOUNT_CACHE_MODE must be"
}

test_rclone_args_are_counted_but_not_checked() {
    __healthy
    printf 'RCLONE_ARG=--no-such-flag\nRCLONE_ARG=-v\n' >> "$RCLONEX_CONFIG_DIR/pairs.d/docs.conf"

    rclonex_run check docs

    assert_status 0
    assert_contains "$RUN_STDOUT" "INFO  docs: 2 extra rclone argument(s) (RCLONE_ARG)"
}

test_rclone_arg_in_global_config_fails() {
    __healthy
    printf 'RCLONE_ARG=--fast-list\n' > "$RCLONEX_CONFIG_DIR/rclonex.conf"

    rclonex_run check docs

    assert_status 1
    assert_contains "$RUN_STDOUT" "FAIL  rclonex.conf is invalid"
    assert_contains "$RUN_STDERR" "rclonex.conf:1: RCLONE_ARG is only allowed in pair files"
}

test_valid_global_config_is_ok() {
    __healthy
    printf 'MOUNT_CACHE_DIR=~/cache\n' > "$RCLONEX_CONFIG_DIR/rclonex.conf"

    rclonex_run check

    assert_status 0
    assert_contains "$RUN_STDOUT" "OK    rclonex.conf"
}

test_ignored_conf_files_warn_but_other_suffixes_do_not() {
    __healthy
    ln -s docs.conf "$RCLONEX_CONFIG_DIR/pairs.d/x.conf"
    __put .hidden.conf ""
    __put "bad id.conf" ""
    mkdir "$RCLONEX_CONFIG_DIR/pairs.d/dir.conf"
    __put off.conf.disabled ""

    rclonex_run check --offline

    assert_status 0
    assert_contains "$RUN_STDOUT" "WARN  pairs.d/x.conf ignored (symlink)"
    assert_contains "$RUN_STDOUT" "WARN  pairs.d/.hidden.conf ignored (dotfile)"
    assert_contains "$RUN_STDOUT" "WARN  pairs.d/bad id.conf ignored (invalid pair ID)"
    assert_contains "$RUN_STDOUT" "WARN  pairs.d/dir.conf ignored (not a regular file)"
    assert_not_contains "$RUN_STDOUT" "disabled"
}

test_local_and_filter_checks() {
    __healthy
    printf 'x' > "$SANDBOX/file"
    __put a.conf "REMOTE=od:A"$'\n'"LOCAL=$SANDBOX/missing"$'\n'"FILTER_FROM=$SANDBOX/nofilter"$'\n'
    __put b.conf "REMOTE=od:B"$'\n'"LOCAL=$SANDBOX/file"$'\n'"FILTER_FROM=$SANDBOX/file"$'\n'

    rclonex_run check --offline

    assert_status 1
    assert_contains "$RUN_STDOUT" "WARN  a: LOCAL $SANDBOX/missing does not exist yet"
    assert_contains "$RUN_STDOUT" "FAIL  a: FILTER_FROM $SANDBOX/nofilter is not a readable file"
    assert_contains "$RUN_STDOUT" "INFO  a: sync mode: none"
    assert_contains "$RUN_STDOUT" "FAIL  b: LOCAL $SANDBOX/file exists but is not a directory"
    assert_contains "$RUN_STDOUT" "OK    b: FILTER_FROM $SANDBOX/file"
}

test_single_pair_checks_only_that_pair() {
    __healthy
    __put other.conf $'REMOTE=od:\nbroken\n'
    ln -s docs.conf "$RCLONEX_CONFIG_DIR/pairs.d/x.conf"

    rclonex_run check docs --offline

    assert_status 0
    assert_not_contains "$RUN_STDOUT" "other"
    assert_not_contains "$RUN_STDOUT" "x.conf"
}

test_unknown_pair_or_extra_argument_is_usage_error() {
    rclonex_run check nope
    assert_status 2
    assert_contains "$RUN_STDERR" "Unknown pair: nope"

    rclonex_run check a b
    assert_status 2

    rclonex_run check --bogus
    assert_status 2
}

test_no_pairs_is_info() {
    mock_reply rclone.version 0 $'rclone v1.68.2\n'

    rclonex_run check

    assert_status 0
    assert_contains "$RUN_STDOUT" "INFO  no pairs configured"
}

test_check_creates_nothing_and_calls_only_read_commands() {
    local before

    __healthy
    before="$(find "$HOME" "$SANDBOX/docs" | sort)"

    rclonex_run check

    assert_status 0
    assert_eq "$before" "$(find "$HOME" "$SANDBOX/docs" | sort)" "check changed the sandbox"
    assert_not_contains "$(mock_calls rclone)" "rclone sync"
    assert_eq "systemctl --user show-environment" "$(mock_calls systemctl)"
    assert_not_contains "$(mock_calls loginctl)" "enable-linger"
}

test_colors_follow_stdout() {
    __healthy
    export FORCE_COLOR=1

    rclonex_run check --offline

    assert_contains "$RUN_STDOUT" $'\e[32mOK\e[0m    rclone'
}

test_missing_fuse_tools_fail() {
    __healthy
    mock_missing fusermount3 fusermount mountpoint

    rclonex_run check --offline

    assert_status 1
    assert_contains "$RUN_STDOUT" "FAIL  neither fusermount3 nor fusermount found"
    assert_contains "$RUN_STDOUT" "FAIL  mountpoint not found"
}

test_fusermount_fallback_is_ok() {
    __healthy
    mock_missing fusermount3

    rclonex_run check --offline

    assert_status 0
    assert_contains "$RUN_STDOUT" "OK    fusermount"$'\n'
}

test_mount_keys_on_a_sync_pair_warn() {
    __healthy
    printf 'MOUNT_CACHE_MODE=full\nMOUNT_CACHE_MAX_AGE=1h\n' >> "$RCLONEX_CONFIG_DIR/pairs.d/docs.conf"
    printf 'MOUNT_CACHE_MODE=minimal\n' > "$RCLONEX_CONFIG_DIR/rclonex.conf"

    rclonex_run check --offline

    assert_status 0
    assert_contains "$RUN_STDOUT" "WARN  docs: MOUNT_CACHE_MODE MOUNT_CACHE_MAX_AGE have no effect on a sync pair"
}

test_sync_pair_with_a_unit_fails() {
    __healthy
    __unit docs "$RCLONEX_REPO_DIR/rclonex"

    rclonex_run check docs --offline

    assert_status 1
    assert_contains "$RUN_STDOUT" "FAIL  docs: sync pair has a service, which cannot mount it (run 'rclonex service disable docs', or 'rclonex edit docs --unset SYNC_MODE')"
}

test_sync_pair_with_an_unmanaged_unit_does_not_fail() {
    __healthy
    mkdir -p "$RCLONEX_UNIT_DIR"
    printf '[Unit]\n' > "$RCLONEX_UNIT_DIR/rclonex-docs.service"

    rclonex_run check docs --offline

    assert_not_contains "$RUN_STDOUT" "sync pair has a service"
}

test_global_mount_defaults_do_not_warn() {
    __healthy
    printf 'MOUNT_CACHE_MODE=minimal\n' > "$RCLONEX_CONFIG_DIR/rclonex.conf"

    rclonex_run check --offline

    assert_not_contains "$RUN_STDOUT" "have no effect"
}

test_mounted_pair_is_reported() {
    mkdir -p "$SANDBOX/photos"
    __put photos.conf "REMOTE=od:P"$'\n'"LOCAL=$SANDBOX/photos"$'\n'
    mock_reply rclone.listremotes 0 $'od:\n'
    mock_reply mountpoint 0

    rclonex_run check --offline

    assert_contains "$RUN_STDOUT" "INFO  photos: sync mode: none (mount pair)"
    assert_contains "$RUN_STDOUT" "INFO  photos: mounted at $SANDBOX/photos"
}

test_help_forms() {
    rclonex_run check --help
    assert_status 0
    assert_contains "$RUN_STDOUT" "Usage: rclonex check [<pair>] [--offline]"
}

# __unit <pair> <exec path>: a managed unit running <exec path>.
__unit() {
    mkdir -p "$RCLONEX_UNIT_DIR"
    printf '# Managed by rclonex\n[Service]\nExecStart=%s mount --foreground %s\n' "$2" "$1" > "$RCLONEX_UNIT_DIR/rclonex-$1.service"
}

test_unit_checks_report_moved_repo_orphan_and_unmanaged() {
    local before

    __healthy
    __unit docs "$RCLONEX_REPO_DIR/rclonex"
    __unit ghost "$RCLONEX_REPO_DIR/rclonex"
    __unit moved /old/place/rclonex
    printf '[Unit]\n' > "$RCLONEX_UNIT_DIR/rclonex-mine.service"
    mock_reply systemctl.is-enabled 0 $'enabled\n'
    mock_reply systemctl.is-active 0 $'active\n'
    mock_reply systemctl.show-environment 0 "PATH=$SANDBOX/bin"$'\n'
    before="$(find "$HOME" | sort)"

    rclonex_run check --offline

    assert_status 1
    assert_contains "$RUN_STDOUT" "OK    docs: service (enabled, active)"
    assert_contains "$RUN_STDOUT" "WARN  ghost: orphan service without a pair file (run 'rclonex service disable ghost')"
    assert_contains "$RUN_STDOUT" "FAIL  moved: service runs /old/place/rclonex, which is missing"
    assert_contains "$RUN_STDOUT" "WARN  rclonex-mine.service is not managed by rclonex"
    assert_not_contains "$RUN_STDOUT" "not on the systemd user manager's PATH"
    assert_eq "$before" "$(find "$HOME" | sort)" "check changed files"
}

test_linger_off_is_warn_with_enabled_units_and_info_otherwise() {
    __healthy
    mock_reply loginctl 0 $'no\n'

    rclonex_run check --offline
    assert_contains "$RUN_STDOUT" "INFO  linger is off"
    # shellcheck disable=SC2016 # the literal $USER hint is expected
    assert_contains "$RUN_STDOUT" 'loginctl enable-linger "$USER"'

    __unit docs "$RCLONEX_REPO_DIR/rclonex"
    mock_reply systemctl.is-enabled 0 $'enabled\n'
    rclonex_run check --offline
    assert_contains "$RUN_STDOUT" "WARN  linger is off"
    assert_not_contains "$(mock_calls loginctl)" "enable-linger"
}

test_manager_environment_warnings_need_a_unit() {
    __healthy
    export RCLONE_CONFIG="$SANDBOX/rclone.conf"
    mock_reply systemctl.show-environment 0 $'PATH=/usr/bin\n'

    rclonex_run check --offline
    assert_not_contains "$RUN_STDOUT" "PATH"
    assert_not_contains "$RUN_STDOUT" "RCLONE_CONFIG"

    __unit docs "$RCLONEX_REPO_DIR/rclonex"
    rclonex_run check --offline
    assert_contains "$RUN_STDOUT" "WARN  rclone ($SANDBOX/bin) is not on the systemd user manager's PATH"
    assert_contains "$RUN_STDOUT" "WARN  RCLONE_CONFIG differs for the systemd user manager; services use the default rclone config"
}

test_unreachable_manager_skips_state_checks() {
    __healthy
    __unit docs "$RCLONEX_REPO_DIR/rclonex"
    mock_reply systemctl.show-environment 1

    rclonex_run check --offline

    assert_contains "$RUN_STDOUT" "WARN  systemd user manager unreachable; service state checks skipped"
    assert_contains "$RUN_STDOUT" "OK    docs: service"$'\n'
    assert_contains "$RUN_STDOUT" "SKIP  linger (user manager unreachable)"
}

test_stale_mount_warns_and_skips_the_local_check() {
    __put photos.conf "REMOTE=od:P"$'\n'"LOCAL=$SANDBOX/photos"$'\n'
    mock_reply rclone.listremotes 0 $'od:\n'
    mock_stale_mount "$SANDBOX/photos"

    rclonex_run check --offline

    assert_contains "$RUN_STDOUT" "WARN  photos: stale mount at $SANDBOX/photos (rclone is no longer running; run 'rclonex unmount photos')"
    assert_not_contains "$RUN_STDOUT" "photos: LOCAL"
    assert_no_mock_calls fusermount3
}

test_missing_flock_fails() {
    __healthy
    mock_missing flock

    rclonex_run check

    assert_status 1
    assert_contains "$RUN_STDOUT" "FAIL  flock not found (part of util-linux); sync cannot lock pairs"
}

# --- schedules (D81) ---------------------------------------------------------

# __scheduled <spec>: the healthy pair "docs" (copy-push) with SCHEDULE=<spec>
# and its schedule enabled.
__scheduled() {
    __healthy
    __put docs.conf "REMOTE=od:Docs"$'\n'"LOCAL=$SANDBOX/docs"$'\n'"SYNC_MODE=copy-push"$'\n'"SCHEDULE=$1"$'\n'
    mock_reply systemctl.show-environment 0 "PATH=$SANDBOX/bin:/usr/bin:/bin"$'\n'
    rclonex_run schedule enable docs -y
    assert_status 0
}

test_enabled_schedule_is_ok_and_does_not_need_linger() {
    __scheduled 15m
    mock_reply systemctl.is-enabled 0 $'enabled\n'
    mock_reply loginctl 0 $'no\n'

    rclonex_run check

    assert_status 0
    assert_contains "$RUN_STDOUT" "OK    docs: schedule 15m (*-*-* *:00/15:00)"
    assert_contains "$RUN_STDOUT" "OK    docs: schedule (enabled,"
    assert_contains "$RUN_STDOUT" "INFO  linger is off"
    assert_contains "$(mock_calls systemctl)" "is-enabled rclonex-docs.timer"
}

test_changed_schedule_warns_to_restart() {
    __scheduled 15m
    __put docs.conf "REMOTE=od:Docs"$'\n'"LOCAL=$SANDBOX/docs"$'\n'"SYNC_MODE=copy-push"$'\n'"SCHEDULE=1h"$'\n'

    rclonex_run check docs

    assert_contains "$RUN_STDOUT" "WARN  docs: schedule units differ from the pair file (run 'rclonex schedule restart docs')"
}

test_schedule_set_but_not_enabled_and_invalid_schedule() {
    __healthy
    __put docs.conf "REMOTE=od:Docs"$'\n'"LOCAL=$SANDBOX/docs"$'\n'"SYNC_MODE=push"$'\n'"SCHEDULE=1d"$'\n'

    rclonex_run check docs
    assert_status 0
    assert_contains "$RUN_STDOUT" "INFO  docs: SCHEDULE 1d is set but not enabled (run 'rclonex schedule enable docs')"

    __put docs.conf "REMOTE=od:Docs"$'\n'"LOCAL=$SANDBOX/docs"$'\n'"SYNC_MODE=push"$'\n'"SCHEDULE=45m"$'\n'
    rclonex_run check docs
    assert_status 1
    assert_contains "$RUN_STDOUT" "FAIL  docs: SCHEDULE 45m does not divide an hour or a day evenly"
}

test_mount_pair_with_schedule_keys_and_units() {
    __scheduled 15m
    __put docs.conf "REMOTE=od:Docs"$'\n'"LOCAL=$SANDBOX/docs"$'\n'"SCHEDULE=15m"$'\n'

    rclonex_run check docs

    assert_status 1
    assert_contains "$RUN_STDOUT" "WARN  docs: SCHEDULE have no effect on a mount pair"
    assert_contains "$RUN_STDOUT" "FAIL  docs: mount pair has a schedule, which cannot sync it (run 'rclonex schedule disable docs')"
    assert_not_contains "$RUN_STDOUT" "sync pair has a service"
}

test_orphan_and_moved_schedule() {
    __scheduled 15m
    sed -i "s|$RCLONEX_REPO_DIR/rclonex|/old/place/rclonex|g" "$RCLONEX_UNIT_DIR/rclonex-docs.service"
    rm -f "$RCLONEX_CONFIG_DIR/pairs.d/docs.conf"

    rclonex_run check

    assert_status 1
    assert_contains "$RUN_STDOUT" "FAIL  docs: schedule runs /old/place/rclonex, which is missing (repo moved? run 'rclonex schedule restart docs')"
    assert_contains "$RUN_STDOUT" "WARN  docs: orphan schedule (no pair file; every run fails): run 'rclonex schedule disable docs'"
}

test_schedule_tools_old_systemd_and_missing_notify_send() {
    __scheduled 15m
    mock_reply systemctl 0 $'systemd 239 (239)\n'
    mock_missing notify-send

    rclonex_run check

    assert_status 1
    assert_contains "$RUN_STDOUT" "FAIL  systemd 239 is too old for schedules"
    assert_contains "$RUN_STDOUT" "INFO  notify-send not found; failed scheduled runs are only in the journal"
}

main() {
    harness_main
}

main "$@"
