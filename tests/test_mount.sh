#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# __pair <id> [extra lines]: a mount pair on od:<id> with LOCAL $SANDBOX/<id>.
__pair() {
    mkdir -p "$RCLONEX_CONFIG_DIR/pairs.d"
    printf 'REMOTE=od:%s\nLOCAL=%s\n%s' "$1" "$SANDBOX/$1" "${2:-}" > "$RCLONEX_CONFIG_DIR/pairs.d/$1.conf"
    mock_reply rclone.listremotes 0 $'od:\n'
}

__mount_args() {
    printf 'mount od:%s %s --vfs-cache-mode %s --cache-dir %s --vfs-cache-max-size %s --vfs-cache-max-age %s' \
        "$1" "$SANDBOX/$1" "${2:-writes}" "${3:-$HOME/.cache/rclone}" "${4:-1G}" "${5:-720h}"
}

test_background_mount_uses_daemon_and_creates_local() {
    __pair photos
    mock_then rclone.mount mountpoint 0

    rclonex_run mount photos

    assert_status 0
    assert_contains "$RUN_STDERR" "Created mount point $SANDBOX/photos"
    assert_contains "$RUN_STDERR" "[ OK ] [photos] mounted od:photos at $SANDBOX/photos"
    assert_eq "rclone listremotes
rclone $(__mount_args photos) --daemon" "$(mock_calls rclone)"
    [[ -d "$SANDBOX/photos" ]]
}

test_global_defaults_apply_and_pair_values_win() {
    __pair photos $'MOUNT_CACHE_MODE=full\n'
    mkdir -p "$RCLONEX_CONFIG_DIR"
    printf 'MOUNT_CACHE_MODE=minimal\nMOUNT_CACHE_MAX_SIZE=5G\nMOUNT_CACHE_DIR=~/cache\n' > "$RCLONEX_CONFIG_DIR/rclonex.conf"
    mock_then rclone.mount mountpoint 0

    rclonex_run mount photos

    assert_status 0
    assert_contains "$(mock_calls rclone)" "rclone $(__mount_args photos full "$HOME/cache" 5G) --daemon"
}

test_filter_from_is_passed() {
    __pair photos $'FILTER_FROM=/data/my filters.txt\n'
    mock_then rclone.mount mountpoint 0

    rclonex_run mount photos

    assert_status 0
    assert_contains "$(mock_calls rclone)" "--filter-from /data/my\\ filters.txt --daemon"
}

test_vol_name_sets_volume_and_device_name() {
    __pair photos $'MOUNT_VOL_NAME="My Photos"\n'
    mock_then rclone.mount mountpoint 0

    rclonex_run mount photos

    assert_status 0
    assert_contains "$(mock_calls rclone)" "rclone $(__mount_args photos) --volname My\\ Photos --devname My\\ Photos --daemon"
}

test_foreground_execs_rclone_keeping_the_pid() {
    __pair photos

    # shellcheck disable=SC2016 # expanded by the inner bash
    run_cmd bash -c 'echo $$ > "$SANDBOX/started"; exec "$1" mount photos --foreground' _ "$RCLONEX_REPO_DIR/rclonex"

    assert_status 0
    assert_eq "$(cat "$SANDBOX/started")" "$(cat "$MOCK_STATE/rclone.pid")" "mount --foreground did not exec rclone"
    assert_contains "$(mock_calls rclone)" "rclone $(__mount_args photos)"
    assert_not_contains "$(mock_calls rclone)" "--daemon"
}

test_args_after_double_dash_come_before_daemon() {
    __pair photos
    mock_then rclone.mount mountpoint 0

    rclonex_run mount photos -- --vfs-cache-mode=full --exclude "a b" --daemon-timeout=5s

    assert_status 0
    assert_eq "rclone $(__mount_args photos) --vfs-cache-mode=full --exclude a\\ b --daemon-timeout=5s --daemon" "$(mock_calls rclone | tail -n 1)"
    assert_contains "$RUN_STDERR" "[INFO] [photos] rclone $(__mount_args photos) --vfs-cache-mode=full --exclude a\\ b --daemon-timeout=5s --daemon"
}

test_foreground_execs_with_args_and_logs_the_command() {
    __pair photos

    rclonex_run mount photos --foreground -- --read-only

    assert_status 0
    assert_eq "rclone $(__mount_args photos) --read-only" "$(mock_calls rclone | tail -n 1)"
    assert_contains "$RUN_STDERR" "[INFO] [photos] mounting od:photos at $SANDBOX/photos (foreground)"
    assert_contains "$RUN_STDERR" "[INFO] [photos] rclone $(__mount_args photos) --read-only"
}

test_daemon_after_double_dash_is_refused() {
    local arg

    __pair photos

    for arg in --daemon --daemon=true; do
        rclonex_run mount photos -- -v "$arg"

        assert_status 2
        assert_contains "$RUN_STDERR" "--daemon is set by rclonex"
        assert_not_contains "$(mock_calls rclone)" "rclone mount"
        [[ ! -e "$SANDBOX/photos" ]]
    done
}

test_pair_after_double_dash_is_not_a_pair() {
    __pair photos

    rclonex_run mount -- photos

    assert_status 2
    assert_contains "$RUN_STDERR" "Specify exactly one pair"
    assert_no_mock_calls rclone
}

test_rclone_args_come_before_double_dash_args_and_daemon() {
    __pair photos $'RCLONE_ARG=--vfs-cache-mode=full\nRCLONE_ARG=--daemon\n'
    mock_then rclone.mount mountpoint 0

    rclonex_run mount photos -- --read-only

    assert_status 0
    assert_eq "rclone $(__mount_args photos) --vfs-cache-mode=full --daemon --read-only --daemon" "$(mock_calls rclone | tail -n 1)"
}

test_foreground_execs_with_rclone_args() {
    __pair photos $'RCLONE_ARG=--read-only\n'

    rclonex_run mount photos --foreground

    assert_status 0
    assert_eq "rclone $(__mount_args photos) --read-only" "$(mock_calls rclone | tail -n 1)"
    assert_contains "$RUN_STDERR" "[INFO] [photos] rclone $(__mount_args photos) --read-only"
}

test_sync_pair_is_refused() {
    __pair docs $'SYNC_MODE=bisync\n'

    rclonex_run mount docs

    assert_status 2
    assert_contains "$RUN_STDERR" "[docs] is a sync pair (SYNC_MODE=bisync)"
    assert_no_mock_calls rclone
}

test_already_mounted_is_refused() {
    __pair photos
    mock_reply mountpoint 0

    rclonex_run mount photos

    assert_status 1
    assert_contains "$RUN_STDERR" "is already a mount point"
    assert_not_contains "$(mock_calls rclone)" "rclone mount"
}

test_non_empty_local_is_refused() {
    __pair photos
    mkdir -p "$SANDBOX/photos"
    touch "$SANDBOX/photos/.hidden"

    rclonex_run mount photos

    assert_status 1
    assert_contains "$RUN_STDERR" "is not empty"
    assert_not_contains "$(mock_calls rclone)" "rclone mount"
}

test_local_that_is_a_file_is_refused() {
    __pair photos
    touch "$SANDBOX/photos"

    rclonex_run mount photos

    assert_status 1
    assert_contains "$RUN_STDERR" "is not a directory"
}

test_missing_remote_is_refused() {
    __pair photos
    mock_reply rclone.listremotes 0 $'other:\n'

    rclonex_run mount photos

    assert_status 1
    assert_contains "$RUN_STDERR" "remote 'od' not found"
    assert_no_file "$SANDBOX/photos"
}

test_missing_fusermount_or_rclone_is_refused() {
    __pair photos
    mock_missing fusermount3 fusermount

    rclonex_run mount photos
    assert_status 1
    assert_contains "$RUN_STDERR" "Neither fusermount3 nor fusermount"

    mock_missing rclone
    rclonex_run mount photos
    assert_status 1
    assert_contains "$RUN_STDERR" "rclone not found"
}

test_daemon_returning_without_a_mount_fails() {
    __pair photos

    rclonex_run mount photos

    assert_status 1
    assert_contains "$RUN_STDERR" "rclone returned but $SANDBOX/photos is not mounted"
}

test_failing_rclone_fails() {
    __pair photos
    mock_reply rclone.mount 1 "" "mount failed"

    rclonex_run mount photos

    assert_status 1
    assert_contains "$RUN_STDERR" "[photos] rclone mount failed"
}

test_usage_errors() {
    rclonex_run mount
    assert_status 2

    rclonex_run mount nope
    assert_status 2
    assert_contains "$RUN_STDERR" "Unknown pair: nope"

    rclonex_run mount a b
    assert_status 2

    rclonex_run mount --bogus
    assert_status 2
}

test_help_forms() {
    rclonex_run mount --help
    assert_status 0
    assert_contains "$RUN_STDOUT" "Usage: rclonex mount <pair> [--foreground]"
}

# __unit_file <pair> [kind]: a managed unit file, of a kind when given.
__unit_file() {
    mkdir -p "$RCLONEX_UNIT_DIR"
    printf '# Managed by rclonex\n%s' "${2:+# Kind: $2$'\n'}" > "$RCLONEX_UNIT_DIR/rclonex-$1.service"
}

test_active_service_is_refused() {
    __pair photos
    __unit_file photos
    mock_reply systemctl.is-active 0 $'active\n'

    rclonex_run mount photos

    assert_status 1
    assert_contains "$RUN_STDERR" "[photos] mounted by its service"
    assert_not_contains "$(mock_calls rclone)" "rclone mount"
}

test_the_service_itself_may_mount_while_activating() {
    __pair photos
    mock_reply systemctl.is-active 0 $'activating\n'
    export RCLONEX_CGROUP_FILE="$SANDBOX/cgroup"
    printf '0::/user.slice/user-1000.slice/user@1000.service/app.slice/rclonex-photos.service\n' > "$RCLONEX_CGROUP_FILE"

    rclonex_run mount photos --foreground

    assert_status 0
    assert_contains "$(mock_calls rclone)" "rclone $(__mount_args photos)"
}

test_another_units_cgroup_does_not_count() {
    __pair photos
    __unit_file photos mount
    mock_reply systemctl.is-active 0 $'activating\n'
    export RCLONEX_CGROUP_FILE="$SANDBOX/cgroup"
    printf '0::/user.slice/user-1000.slice/user@1000.service/app.slice/rclonex-other.service\n' > "$RCLONEX_CGROUP_FILE"

    rclonex_run mount photos --foreground

    assert_status 1
    assert_contains "$RUN_STDERR" "mounted by its service"
}

test_stale_local_is_cleared_then_mounted() {
    __pair photos
    mock_stale_mount "$SANDBOX/photos"
    mock_then rclone.mount mountpoint 0

    rclonex_run mount photos

    assert_status 0
    assert_contains "$RUN_STDERR" "Cleared a stale mount at $SANDBOX/photos"
    assert_eq "fusermount3 -u $SANDBOX/photos" "$(mock_calls fusermount3)"
    assert_contains "$(mock_calls rclone)" "rclone $(__mount_args photos) --daemon"
}

test_stale_local_is_cleared_before_a_foreground_mount() {
    __pair photos
    mock_stale_mount "$SANDBOX/photos"

    rclonex_run mount photos --foreground

    assert_status 0
    assert_eq "fusermount3 -u $SANDBOX/photos" "$(mock_calls fusermount3)"
    assert_contains "$(mock_calls rclone)" "rclone $(__mount_args photos)"
}

test_failed_stale_clear_never_mounts() {
    __pair photos
    mock_stale_mount "$SANDBOX/photos"
    mock_reply fusermount3 1 "" "Device or resource busy"

    rclonex_run mount photos

    assert_status 1
    assert_contains "$RUN_STDERR" "Cannot clear the stale mount"
    assert_not_contains "$(mock_calls rclone)" "rclone mount"
}

main() {
    harness_main
}

main "$@"
