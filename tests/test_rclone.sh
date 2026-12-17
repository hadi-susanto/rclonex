#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

test_available_follows_path() {
    use_lib rclone

    rclone_available

    mock_missing rclone
    run_cmd rclone_available
    assert_status 1
}

test_version_is_read_from_first_line() {
    local version=""

    use_lib rclone
    mock_reply rclone.version 0 $'rclone v1.68.2\n- os/version: test\n'

    rclone_version version

    assert_eq 1.68.2 "$version"
}

test_version_fails_on_unknown_output_or_missing_rclone() {
    local version="unchanged"

    use_lib rclone
    mock_reply rclone.version 0 "something else"

    run_cmd rclone_version version
    assert_status 1

    mock_reply rclone.version 1 ""
    run_cmd rclone_version version
    assert_status 1

    mock_missing rclone
    run_cmd rclone_version version
    assert_status 1
    assert_eq unchanged "$version"
}

test_remote_name_is_the_part_before_the_first_colon() {
    use_lib rclone

    assert_eq onedrive "$(rclone_remote_name "onedrive:Documents/a:b")"
    assert_eq od "$(rclone_remote_name "od:")"
}

test_remote_exists_matches_whole_names_and_lists_once() {
    use_lib rclone
    mock_reply rclone.listremotes 0 $'od:\ngdrive:\n'

    rclone_remote_exists "od:Documents"
    rclone_remote_exists "gdrive:"

    run_cmd rclone_remote_exists "o:x"
    assert_status 1

    run_cmd rclone_remote_exists "odx:"
    assert_status 1

    # run_cmd runs in a subshell, so only the two direct calls share the cache.
    assert_eq 1 "$(mock_calls rclone | grep -c listremotes)" "listremotes ran more than once"
}

test_remote_exists_returns_2_when_listing_fails() {
    use_lib rclone
    mock_reply rclone.listremotes 1 "" "config error"

    run_cmd rclone_remote_exists "od:"
    assert_status 2

    mock_missing rclone
    run_cmd rclone_remote_exists "od:"
    assert_status 2
}

test_reachable_lists_the_remote_root_with_timeouts() {
    use_lib rclone

    rclone_remote_reachable "od:Some/Folder"

    assert_mock_log "rclone lsf --max-depth 1 --dirs-only --contimeout 15s --timeout 30s --retries 1 --low-level-retries 1 od:"
}

test_reachable_fails_when_lsf_fails() {
    use_lib rclone
    mock_reply rclone.lsf 3 "" "unreachable"

    run_cmd rclone_remote_reachable "od:"

    assert_status 3
    assert_eq "" "$RUN_STDERR"
}

test_sync_args_per_mode() {
    local -A config=([REMOTE]="od:Docs" [LOCAL]="/data/docs" [SYNC_MODE]=push [FILTER_FROM]="")
    local -a args=()

    use_lib rclone

    rclone_sync_args config 0 0 args
    assert_eq "sync /data/docs od:Docs" "${args[*]}"

    config[SYNC_MODE]=pull
    rclone_sync_args config 0 0 args
    assert_eq "sync od:Docs /data/docs" "${args[*]}"

    config[SYNC_MODE]=bisync
    rclone_sync_args config 0 0 args
    assert_eq "bisync /data/docs od:Docs" "${args[*]}"
}

test_sync_args_appends_options_in_fixed_order() {
    local -A config=([REMOTE]="od:" [LOCAL]="/data/my docs" [SYNC_MODE]=bisync [FILTER_FROM]="/f/my filters.txt")
    local -a args=()

    use_lib rclone

    rclone_sync_args config 1 1 args

    assert_eq 7 "${#args[@]}"
    assert_eq "bisync|/data/my docs|od:|--filter-from|/f/my filters.txt|--dry-run|--resync" "$(IFS='|'; printf '%s' "${args[*]}")"
}

test_sync_args_never_adds_resync_to_push_or_pull() {
    local -A config=([REMOTE]="od:" [LOCAL]="/data/docs" [SYNC_MODE]=push [FILTER_FROM]="")
    local -a args=()

    use_lib rclone

    rclone_sync_args config 0 1 args

    assert_eq "sync /data/docs od:" "${args[*]}"
}

# shellcheck disable=SC2034 # config is read by name through run_cmd
test_sync_args_fails_without_a_mode() {
    local -A config=([REMOTE]="od:" [LOCAL]="/data/docs" [SYNC_MODE]="" [FILTER_FROM]="")
    local -a args=()

    use_lib rclone

    run_cmd rclone_sync_args config 0 0 args
    assert_status 1

    config[SYNC_MODE]=mirror
    run_cmd rclone_sync_args config 0 0 args
    assert_status 1
}

# shellcheck disable=SC2034 # config is read by name
test_mount_args_use_the_cache_settings_and_no_daemon() {
    local -A config=(
        [REMOTE]="od:Photos" [LOCAL]="/data/my photos" [SYNC_MODE]="" [FILTER_FROM]=""
        [MOUNT_CACHE_MODE]=writes [MOUNT_CACHE_DIR]="/c/rclone" [MOUNT_CACHE_MAX_SIZE]=1G [MOUNT_CACHE_MAX_AGE]=720h
    )
    local -a args=()

    use_lib rclone

    rclone_mount_args config args
    assert_eq "mount|od:Photos|/data/my photos|--vfs-cache-mode|writes|--cache-dir|/c/rclone|--vfs-cache-max-size|1G|--vfs-cache-max-age|720h" "$(IFS='|'; printf '%s' "${args[*]}")"

    config[FILTER_FROM]="/f/my filters.txt"
    rclone_mount_args config args
    assert_eq "--filter-from|/f/my filters.txt" "$(IFS='|'; printf '%s' "${args[*]: -2}")"
    assert_not_contains "${args[*]}" "--daemon"
}

# shellcheck disable=SC2034 # config is read by name
test_mount_args_name_the_volume_and_device() {
    local -A config=(
        [REMOTE]="od:" [LOCAL]="/media/od" [SYNC_MODE]="" [FILTER_FROM]="/f/rules"
        [MOUNT_VOL_NAME]="My OneDrive"
        [MOUNT_CACHE_MODE]=writes [MOUNT_CACHE_DIR]="/c" [MOUNT_CACHE_MAX_SIZE]=1G [MOUNT_CACHE_MAX_AGE]=720h
    )
    local -a args=()

    use_lib rclone

    rclone_mount_args config args

    assert_eq "--volname|My OneDrive|--devname|My OneDrive|--filter-from|/f/rules" "$(IFS='|'; printf '%s' "${args[*]: -6}")"
}

test_sync_args_for_copy_and_move() {
    local -A config=([REMOTE]="od:Docs" [LOCAL]="/data/docs" [SYNC_MODE]=copy-push [FILTER_FROM]="")
    local -a args=()

    use_lib rclone

    rclone_sync_args config 0 0 args
    assert_eq "copy /data/docs od:Docs" "${args[*]}"

    config[SYNC_MODE]=copy-pull
    rclone_sync_args config 0 0 args
    assert_eq "copy od:Docs /data/docs" "${args[*]}"

    config[SYNC_MODE]=move-push
    rclone_sync_args config 0 0 args
    assert_eq "move /data/docs od:Docs" "${args[*]}"

    config[SYNC_MODE]=move-pull
    rclone_sync_args config 0 0 args
    assert_eq "move od:Docs /data/docs" "${args[*]}"
}

# shellcheck disable=SC2034 # config is read by name
test_sync_args_for_move_keep_the_option_order_and_never_resync() {
    local -A config=([REMOTE]="od:" [LOCAL]="/data/my docs" [SYNC_MODE]=move-pull [FILTER_FROM]="/f/my filters.txt")
    local -a args=()

    use_lib rclone

    rclone_sync_args config 1 1 args

    assert_eq "move|od:|/data/my docs|--filter-from|/f/my filters.txt|--dry-run" "$(IFS='|'; printf '%s' "${args[*]}")"

    config[SYNC_MODE]=copy-push
    config[FILTER_FROM]=""
    rclone_sync_args config 0 1 args

    assert_eq "copy /data/my docs od:" "${args[*]}"
}

# shellcheck disable=SC2034 # arrays are read by name
test_sync_args_append_extra_args_last() {
    local -A config=([REMOTE]="od:" [LOCAL]="/data/docs" [SYNC_MODE]=bisync [FILTER_FROM]="/f")
    local -a args=()
    local -a extra=(-v "--exclude=a b")

    use_lib rclone

    rclone_sync_args config 1 1 args extra

    assert_eq "bisync|/data/docs|od:|--filter-from|/f|--dry-run|--resync|-v|--exclude=a b" "$(IFS='|'; printf '%s' "${args[*]}")"

    rclone_sync_args config 0 0 args
    assert_eq "bisync /data/docs od: --filter-from /f" "${args[*]}"
}

# shellcheck disable=SC2034 # arrays are read by name
test_mount_args_append_extra_args_last() {
    local -A config=([REMOTE]="od:" [LOCAL]="/mnt/od" [MOUNT_CACHE_MODE]=writes [MOUNT_CACHE_DIR]="/c" [MOUNT_CACHE_MAX_SIZE]=1G [MOUNT_CACHE_MAX_AGE]=1h [FILTER_FROM]="/f")
    local -a args=()
    local -a extra=(--read-only)

    use_lib rclone

    rclone_mount_args config args extra
    assert_eq "--filter-from /f --read-only" "${args[*]: -3}"

    rclone_mount_args config args
    assert_eq "--filter-from /f" "${args[*]: -2}"
}

# shellcheck disable=SC2034 # arrays are read by name
test_command_line_quotes_for_the_shell() {
    local -a args=(sync "/data/my docs" "od:it's" "" --bwlimit=2M)
    local -a none=()
    local line=""

    use_lib rclone

    rclone_command_line args line
    assert_eq "rclone sync /data/my\\ docs od:it\\'s '' --bwlimit=2M" "$line"

    rclone_command_line none line
    assert_eq "rclone" "$line"
}

test_run_passes_arguments_and_returns_the_status() {
    use_lib rclone
    mock_reply rclone.copy 7 "out" "err"

    run_cmd rclone_run copy "/a b" od:x

    assert_status 7
    assert_eq "out" "$RUN_STDOUT"
    assert_eq "err" "$RUN_STDERR"
    assert_mock_log 'rclone copy /a\ b od:x'
}

test_run_restores_the_callers_traps() {
    local before

    use_lib rclone
    trap 'echo caller-int' INT
    before="$(trap -p INT TERM)"

    rclone_run lsf od:

    assert_eq "$before" "$(trap -p INT TERM)"
    trap - INT

    rclone_run lsf od:

    assert_eq "" "$(trap -p INT TERM)"
}

test_run_returns_rclones_status_after_a_forwarded_sigterm() {
    local status=0
    local self="$BASHPID"

    use_lib rclone
    mock_sleep rclone.copy 30

    (
        while [[ ! -e "$MOCK_STATE/rclone.copy.started" ]]; do
            sleep 0.05
        done

        kill -TERM "$self"
    ) &

    rclone_run copy a b || status=$?

    assert_eq 143 "$status" "rclone_run status"
    assert_eq TERM "$(cat "$MOCK_STATE/rclone.signals")"
}

test_run_does_not_pass_sigint_on() {
    local status=0
    local self="$BASHPID"

    use_lib rclone
    mock_sleep rclone.copy 1

    (
        while [[ ! -e "$MOCK_STATE/rclone.copy.started" ]]; do
            sleep 0.05
        done

        kill -INT "$self"
    ) &

    rclone_run copy a b || status=$?

    assert_eq 0 "$status" "rclone_run status"
    assert_no_file "$MOCK_STATE/rclone.signals"
}

test_reachable_returns_the_interrupt_status() {
    use_lib rclone
    mock_reply rclone.lsf 130

    run_cmd rclone_remote_reachable "od:"

    assert_status 130
}

main() {
    harness_main
}

main "$@"
