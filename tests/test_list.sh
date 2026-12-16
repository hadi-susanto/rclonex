#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

__put() {
    mkdir -p "$RCLONEX_CONFIG_DIR/pairs.d"
    printf '%s' "$2" > "$RCLONEX_CONFIG_DIR/pairs.d/$1.conf"
}

test_no_pairs_prints_hint_on_stderr_only() {
    rclonex_run list

    assert_status 0
    assert_eq "" "$RUN_STDOUT"
    assert_contains "$RUN_STDERR" "No pairs configured"
}

test_table_shows_pairs_with_header() {
    __put docs $'REMOTE=onedrive:Documents\nLOCAL=~/Documents\nSYNC_MODE=bisync\n'
    __put photos $'REMOTE=gdrive:Photos\nLOCAL=/data/photos\nRCLONE_ARG=--read-only\nRCLONE_ARG=-v\n'

    rclonex_run list

    assert_status 0
    assert_eq "PAIR    REMOTE              LOCAL         SYNC    MOUNTED  ENABLED  ACTIVE  ARGS  SCHEDULE
docs    onedrive:Documents  ~/Documents   bisync  no       -        -       -     -
photos  gdrive:Photos       /data/photos  -       no       -        -       2     -" "$RUN_STDOUT"
}

test_porcelain_is_tab_separated_raw_and_uncolored() {
    __put docs $'REMOTE=onedrive:Documents\nLOCAL=~/Documents\nSYNC_MODE=bisync\n'
    __put photos $'REMOTE=gdrive:Photos\nLOCAL=/data/photos\nRCLONE_ARG=--read-only\n'
    export FORCE_COLOR=1

    rclonex_run list --porcelain

    assert_status 0
    assert_eq "docs"$'\t'"onedrive:Documents"$'\t'"$HOME/Documents"$'\t'"bisync"$'\t'"no"$'\t-\t-\t0\t\n'"photos"$'\t'"gdrive:Photos"$'\t'"/data/photos"$'\t'$'\t'"no"$'\t-\t-\t1\t' "$RUN_STDOUT"
    assert_not_contains "$RUN_STDOUT" $'\e['
}

test_table_header_is_bold_only_with_colors() {
    __put docs $'REMOTE=od:\nLOCAL=/data/docs\n'
    export FORCE_COLOR=1

    rclonex_run list

    assert_contains "$RUN_STDOUT" $'\e[1mPAIR'
}

test_invalid_pair_is_skipped_with_warning() {
    __put good $'REMOTE=od:\nLOCAL=/data/good\n'
    __put bad $'REMOTE=od:\n'

    rclonex_run list --porcelain

    assert_status 0
    assert_eq "good"$'\t'"od:"$'\t'"/data/good"$'\t'$'\t'"no"$'\t-\t-\t0\t' "$RUN_STDOUT"
    assert_contains "$RUN_STDERR" "[WARN] [bad] invalid"
    assert_contains "$RUN_STDERR" "LOCAL is required"
}

test_arguments_are_rejected() {
    rclonex_run list docs

    assert_status 2
    assert_contains "$RUN_STDERR" "list takes no arguments"
}

test_unknown_option_is_rejected() {
    rclonex_run list --bogus

    assert_status 2
}

test_help_forms() {
    rclonex_run list --help
    assert_status 0
    assert_contains "$RUN_STDOUT" "Usage: rclonex list [--porcelain]"

    rclonex_run list help
    assert_status 0
    assert_contains "$RUN_STDOUT" "Usage: rclonex list [--porcelain]"
}

test_list_only_asks_mountpoint() {
    __put docs $'REMOTE=od:\nLOCAL=/data/docs\n'

    rclonex_run list

    assert_mock_log "mountpoint -q -- /data/docs"
}

test_mounted_column_shows_yes() {
    __put docs $'REMOTE=od:\nLOCAL=/data/docs\n'
    mock_reply mountpoint 0

    rclonex_run list --porcelain

    assert_eq "docs"$'\t'"od:"$'\t'"/data/docs"$'\t'$'\t'"yes"$'\t-\t-\t0\t' "$RUN_STDOUT"
}

test_service_columns_show_unit_state() {
    __put docs $'REMOTE=od:\nLOCAL=/data/docs\n'
    __put photos $'REMOTE=od:\nLOCAL=/data/photos\n'
    mkdir -p "$RCLONEX_UNIT_DIR"
    printf '# Managed by rclonex\n' > "$RCLONEX_UNIT_DIR/rclonex-photos.service"
    mock_reply systemctl.is-enabled 0 $'enabled\n'
    mock_reply systemctl.is-active 0 $'active\n'

    rclonex_run list --porcelain

    assert_eq "docs"$'\t'"od:"$'\t'"/data/docs"$'\t\tno\t-\t-\t0\t\n'"photos"$'\t'"od:"$'\t'"/data/photos"$'\t\tno\tenabled\tactive\t0\t' "$RUN_STDOUT"
}

test_service_columns_show_question_marks_without_manager() {
    __put photos $'REMOTE=od:\nLOCAL=/data/photos\n'
    mkdir -p "$RCLONEX_UNIT_DIR"
    printf '# Managed by rclonex\n' > "$RCLONEX_UNIT_DIR/rclonex-photos.service"
    mock_reply systemctl.show-environment 1

    rclonex_run list --porcelain

    assert_eq "photos"$'\t'"od:"$'\t'"/data/photos"$'\t\tno\t?\t?\t0\t' "$RUN_STDOUT"
}

test_mounted_column_shows_stale() {
    __put docs $'REMOTE=od:\nLOCAL=/data/docs\n'
    mock_stale_mount /data/docs

    rclonex_run list --porcelain

    assert_eq "docs"$'\t'"od:"$'\t'"/data/docs"$'\t'$'\t'"stale"$'\t-\t-\t0\t' "$RUN_STDOUT"
}

test_sync_pair_shows_its_timer_and_schedule() {
    mkdir -p "$RCLONEX_CONFIG_DIR/pairs.d" "$RCLONEX_UNIT_DIR"
    printf 'REMOTE=od:\nLOCAL=/data/docs\nSYNC_MODE=push\nSCHEDULE="Mon..Fri 09:00"\n' > "$RCLONEX_CONFIG_DIR/pairs.d/docs.conf"
    printf '# Managed by rclonex\n# Kind: schedule\n' > "$RCLONEX_UNIT_DIR/rclonex-docs.timer"
    mock_reply systemctl.show-environment 0 $'PATH=/usr/bin\n'
    mock_reply systemctl.is-enabled 0 $'enabled\n'
    mock_reply systemctl.is-active 0 $'active\n'

    rclonex_run list --porcelain

    assert_status 0
    assert_eq "docs"$'\t'"od:"$'\t'"/data/docs"$'\t'"push"$'\t'"no"$'\tenabled\tactive\t0\t'"Mon..Fri 09:00" "$RUN_STDOUT"
    assert_contains "$(mock_calls systemctl)" "is-enabled rclonex-docs.timer"
}

main() {
    harness_main
}

main "$@"
