#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

readonly __valid=$'REMOTE=od:\nLOCAL=/data/docs\n'

__pair_file() {
    printf '%s\n' "$RCLONEX_CONFIG_DIR/pairs.d/docs.conf"
}

__put_pair() {
    mkdir -p "$RCLONEX_CONFIG_DIR/pairs.d"
    printf '%s' "$__valid" > "$(__pair_file)"
}

# Edits docs interactively, typing $1; more arguments go to edit.
__ask() {
    local input="$1"
    shift

    run_tty "$input" "$RCLONEX_REPO_DIR/rclonex" edit "$@"
}

# Writes the docs pair file with the given content.
__put_docs() {
    mkdir -p "$RCLONEX_CONFIG_DIR/pairs.d"
    printf '%s' "$1" > "$(__pair_file)"
}

__global_file() {
    printf '%s\n' "$RCLONEX_CONFIG_DIR/rclonex.conf"
}

__add_unit() {
    mkdir -p "$RCLONEX_UNIT_DIR"
    printf '# Managed by rclonex\n' > "$RCLONEX_UNIT_DIR/rclonex-docs.service"
}

__assert_no_temp_files() {
    assert_eq "docs.conf" "$(ls -A "$RCLONEX_CONFIG_DIR/pairs.d")" "temporary copy left behind"
}

test_needs_a_terminal() {
    __put_pair

    rclonex_run edit docs

    assert_status 2
    assert_contains "$RUN_STDERR" "edit needs a terminal to ask; use --set KEY=VALUE or --unset KEY"
}

test_editor_option_is_gone() {
    __put_pair

    rclonex_run edit docs -e

    assert_status 2
    assert_contains "$RUN_STDERR" "Unknown option: -e"
}

test_unknown_pair_is_usage_error() {
    rclonex_run edit nope

    assert_status 2
    assert_contains "$RUN_STDERR" "Unknown pair: nope"
}

# --- interactive (D42) ------------------------------------------------------

# Nine answers accept every prompt of a mount pair: REMOTE, LOCAL, sync mode,
# FILTER_FROM, volume name, cache mode, dir, size, age.
readonly __keep_all=$'\n\n\n\n\n\n\n\n\n'

test_interactive_keeping_every_value_changes_nothing() {
    __put_pair

    __ask "$__keep_all" docs

    assert_status 0
    assert_contains "$RUN_STDOUT" "Remote (name:path"
    assert_contains "$RUN_STDOUT" "1) none (current)"
    assert_contains "$RUN_STDOUT" "Cache directory (empty = $HOME/.cache/rclone, built-in)"
    assert_contains "$RUN_STDOUT" "No changes"
    assert_eq "$__valid" "$(cat "$(__pair_file)")"$'\n'
    __assert_no_temp_files
}

test_interactive_change_is_summarized_saved_and_keeps_comments() {
    __put_docs $'# my docs\nREMOTE=od:\n\n# where\nLOCAL=/data/docs\n'

    # Keep REMOTE, LOCAL, mode, filter; name "Drive"; cache mode 5 (full);
    # keep dir, size, age; save.
    __ask $'\n\n\n\nDrive\n5\n\n\n\ny\n' docs

    assert_status 0
    assert_contains "$RUN_STDOUT" "MOUNT_VOL_NAME: (unset) -> Drive"
    assert_contains "$RUN_STDOUT" "MOUNT_CACHE_MODE: (unset) -> full"
    assert_contains "$RUN_STDOUT" "Saved pair docs"
    assert_eq $'# my docs\nREMOTE=od:\n\n# where\nLOCAL=/data/docs\nMOUNT_VOL_NAME="Drive"\nMOUNT_CACHE_MODE="full"' "$(cat "$(__pair_file)")"
    __assert_no_temp_files
}

test_interactive_default_cache_mode_unsets_it() {
    __put_docs $'REMOTE=od:\nLOCAL=/data/docs\nMOUNT_CACHE_MODE=full\n'

    __ask $'\n\n\n\n\n1\n\n\n\ny\n' docs

    assert_status 0
    assert_contains "$RUN_STDOUT" "5) full (current)"
    assert_contains "$RUN_STDOUT" "MOUNT_CACHE_MODE: full -> (unset)"
    assert_eq "$__valid" "$(cat "$(__pair_file)")"$'\n'
}

test_interactive_sync_mode_drops_mount_settings() {
    __put_docs $'REMOTE=od:\nLOCAL=/data/docs\nMOUNT_CACHE_MODE=full\nMOUNT_VOL_NAME=Drive\n'

    __ask $'\n\n2\n\n\n\n\ny\n' docs

    assert_status 0
    assert_not_contains "$RUN_STDOUT" "Volume name"
    assert_contains "$RUN_STDOUT" "MOUNT_VOL_NAME: Drive -> (unset)"
    assert_eq $'REMOTE=od:\nLOCAL=/data/docs\nSYNC_MODE="push"' "$(cat "$(__pair_file)")"
}

test_interactive_sync_mode_with_a_unit_is_asked_again() {
    __put_pair
    __add_unit

    __ask $'\n\n2\n1\n\n\n\n\n\n\n' docs

    assert_status 0
    assert_contains "$RUN_STDOUT" "Run 'rclonex service disable docs' before adding SYNC_MODE"
    assert_contains "$RUN_STDOUT" "No changes"
}

test_interactive_invalid_answer_is_asked_again() {
    __put_pair

    __ask $'\n\n\nrelative\n\n\n\n\n\n\n' docs

    assert_status 0
    assert_contains "$RUN_STDOUT" "FILTER_FROM must be an absolute path"
    assert_contains "$RUN_STDOUT" "No changes"
}

test_interactive_declined_save_changes_nothing() {
    __put_pair

    __ask $'\n\n\n\nDrive\n\n\n\n\nn\n' docs

    assert_status 1
    assert_contains "$RUN_STDOUT" "Changes discarded"
    assert_eq "$__valid" "$(cat "$(__pair_file)")"$'\n'
    __assert_no_temp_files
}

test_interactive_cancel_changes_nothing() {
    __put_pair

    # Ctrl-D only cancels on an empty line, so it is typed at the sync mode.
    __ask $'\n\n\004' docs

    assert_status 1
    assert_contains "$RUN_STDOUT" "Cancelled; nothing was changed"
    __assert_no_temp_files
}

test_interactive_invalid_file_points_to_check() {
    __put_docs $'REMOTE=od:\nLOCAL=/data/docs\nBROKEN\n'

    __ask "" docs

    assert_status 1
    assert_contains "$RUN_STDOUT" "Fix $(__pair_file) by hand, then run 'rclonex check docs'"
}

test_interactive_save_with_active_service_warns_to_restart() {
    __put_pair
    __add_unit
    mock_reply systemctl.is-active 0 $'active\n'

    __ask $'\n\n\n\nDrive\n\n\n\n\ny\n' docs

    assert_status 0
    assert_contains "$RUN_STDOUT" "run 'rclonex service restart docs' to apply"
}

# --- RCLONE_ARG (D60, D65) ----------------------------------------------------

test_set_or_unset_rclone_arg_is_refused_and_changes_nothing() {
    local content=$'REMOTE=od:\nLOCAL=/data/docs\nRCLONE_ARG=-v\n'

    __put_docs "$content"

    rclonex_run edit docs --set LOCAL=/x --set RCLONE_ARG=--fast-list
    assert_status 2
    assert_contains "$RUN_STDERR" "RCLONE_ARG is edited by hand in $(__pair_file) (one flag per line)"

    rclonex_run edit docs --unset RCLONE_ARG
    assert_status 2
    assert_contains "$RUN_STDERR" "RCLONE_ARG is edited by hand"

    assert_eq "$content" "$(cat "$(__pair_file)")"$'\n'
    __assert_no_temp_files
}

test_set_keeps_rclone_arg_lines_and_prints_the_hint() {
    __put_docs $'RCLONE_ARG=-v\nREMOTE=od:\nLOCAL=/data/docs\nRCLONE_ARG="--backup-dir=od:Old x"\n'

    rclonex_run edit docs --set MOUNT_VOL_NAME=Drive

    assert_status 0
    assert_eq $'RCLONE_ARG=-v\nREMOTE=od:\nLOCAL=/data/docs\nRCLONE_ARG="--backup-dir=od:Old x"\nMOUNT_VOL_NAME="Drive"' "$(cat "$(__pair_file)")"
    assert_contains "$RUN_STDERR" "Advanced: extra rclone flags go in $(__pair_file) as RCLONE_ARG lines, edited by hand"
    assert_not_contains "$RUN_STDERR" "check they fit"
}

test_invalid_rclone_arg_makes_edit_report_the_pair_invalid() {
    __put_docs $'REMOTE=od:\nLOCAL=/data/docs\nRCLONE_ARG=2M\n'

    rclonex_run edit docs --set MOUNT_VOL_NAME=Drive

    assert_status 1
    assert_contains "$RUN_STDERR" "docs.conf:3: RCLONE_ARG must be a flag starting with -"
    assert_not_contains "$(cat "$(__pair_file)")" "MOUNT_VOL_NAME"
}

test_set_or_unset_sync_mode_warns_when_rclone_args_exist() {
    __put_docs $'REMOTE=od:\nLOCAL=/data/docs\nRCLONE_ARG=--fast-list\nRCLONE_ARG=-v\n'

    rclonex_run edit docs --set SYNC_MODE=bisync
    assert_status 0
    assert_contains "$RUN_STDERR" "[docs] has 2 RCLONE_ARG line(s); check they fit the new sync command"

    rclonex_run edit docs --set SYNC_MODE=push
    assert_status 0
    assert_not_contains "$RUN_STDERR" "check they fit"

    rclonex_run edit docs --unset SYNC_MODE
    assert_status 0
    assert_contains "$RUN_STDERR" "[docs] has 2 RCLONE_ARG line(s); check they fit the new mount command"
}

test_sync_mode_change_without_rclone_args_does_not_warn() {
    __put_pair

    rclonex_run edit docs --set SYNC_MODE=bisync

    assert_status 0
    assert_not_contains "$RUN_STDERR" "check they fit"
}

test_interactive_lists_rclone_args_and_keeps_them() {
    __put_docs $'REMOTE=od:\nLOCAL=/data/docs\nRCLONE_ARG="--backup-dir=od:Old x"\nRCLONE_ARG=-v\n'

    __ask $'\n\n2\n\n\n\n\ny\n' docs

    assert_status 0
    assert_contains "$RUN_STDOUT" "[docs] extra rclone flags (RCLONE_ARG, edited by hand in ~/.config/rclonex/pairs.d/docs.conf):"
    assert_contains "$RUN_STDOUT" "         --backup-dir=od:Old\\ x"
    assert_contains "$RUN_STDOUT" "         -v"
    assert_contains "$RUN_STDOUT" "check they fit the new sync command"
    assert_eq $'REMOTE=od:\nLOCAL=/data/docs\nRCLONE_ARG="--backup-dir=od:Old x"\nRCLONE_ARG=-v\nSYNC_MODE="push"' "$(cat "$(__pair_file)")"
}

test_interactive_without_rclone_args_lists_nothing() {
    __put_pair

    __ask "$__keep_all" docs

    assert_status 0
    assert_not_contains "$RUN_STDOUT" "extra rclone flags"
}

test_global_set_rclone_arg_is_an_unknown_key() {
    rclonex_run edit --global --set RCLONE_ARG=-v

    assert_status 2
    assert_contains "$RUN_STDERR" "Unknown key: RCLONE_ARG"
}

# --- --set / --unset ----------------------------------------------------------

test_set_and_unset_change_only_their_lines() {
    __put_docs $'# docs\nREMOTE=od:\nLOCAL=/data/docs\nMOUNT_CACHE_MODE=full\nMOUNT_CACHE_MAX_AGE=30d\n'

    rclonex_run edit docs --set "MOUNT_VOL_NAME=My Drive" --unset MOUNT_CACHE_MODE --set MOUNT_CACHE_MAX_AGE= --set LOCAL=/data/docs

    assert_status 0
    assert_contains "$RUN_STDERR" "Saved pair docs"
    assert_eq $'# docs\nREMOTE=od:\nLOCAL=/data/docs\nMOUNT_VOL_NAME="My Drive"' "$(cat "$(__pair_file)")"
    __assert_no_temp_files
}

test_set_to_the_current_value_changes_nothing() {
    __put_pair

    rclonex_run edit docs --set LOCAL=/data/docs --unset FILTER_FROM

    assert_status 0
    assert_contains "$RUN_STDERR" "No changes"
    assert_eq "$__valid" "$(cat "$(__pair_file)")"$'\n'
}

test_set_usage_errors_change_nothing() {
    __put_docs $'REMOTE=od:\nLOCAL=/data/docs\nSYNC_MODE=push\n'

    rclonex_run edit docs --set NOPE=1
    assert_status 2
    assert_contains "$RUN_STDERR" "Unknown key: NOPE"

    rclonex_run edit docs --unset REMOTE
    assert_status 2
    assert_contains "$RUN_STDERR" "REMOTE is required"

    rclonex_run edit docs --set MOUNT_CACHE_MODE=all
    assert_status 2
    assert_contains "$RUN_STDERR" "MOUNT_CACHE_MODE must be"

    rclonex_run edit docs --set LOCAL=/a --unset LOCAL
    assert_status 2
    assert_contains "$RUN_STDERR" "LOCAL is given more than once"

    rclonex_run edit docs --set LOCAL
    assert_status 2
    assert_contains "$RUN_STDERR" "expects KEY=VALUE"

    rclonex_run edit docs --set MOUNT_VOL_NAME=Drive
    assert_status 2
    assert_contains "$RUN_STDERR" "MOUNT_VOL_NAME only applies to mount pairs"

    assert_eq $'REMOTE=od:\nLOCAL=/data/docs\nSYNC_MODE=push' "$(cat "$(__pair_file)")"
}

test_set_mount_key_while_leaving_sync_mode_is_allowed() {
    __put_docs $'REMOTE=od:\nLOCAL=/data/docs\nSYNC_MODE=push\n'

    rclonex_run edit docs --set SYNC_MODE=none --set MOUNT_CACHE_MODE=full

    assert_status 0
    assert_eq $'REMOTE=od:\nLOCAL=/data/docs\nMOUNT_CACHE_MODE="full"' "$(cat "$(__pair_file)")"
}

test_set_sync_mode_with_a_unit_is_refused() {
    __put_pair
    __add_unit

    rclonex_run edit docs --set SYNC_MODE=push

    assert_status 1
    assert_contains "$RUN_STDERR" "Run 'rclonex service disable docs' before adding SYNC_MODE"
    assert_eq "$__valid" "$(cat "$(__pair_file)")"$'\n'
    __assert_no_temp_files
}

test_set_on_an_invalid_file_changes_nothing() {
    __put_docs $'REMOTE=od:\nLOCAL=/data/docs\nBROKEN\n'

    rclonex_run edit docs --set MOUNT_VOL_NAME=Drive

    assert_status 1
    assert_contains "$RUN_STDERR" "malformed line"
    assert_contains "$RUN_STDERR" "then run 'rclonex check docs'"
    assert_eq $'REMOTE=od:\nLOCAL=/data/docs\nBROKEN' "$(cat "$(__pair_file)")"
}

# --- --global (D44, D45) -------------------------------------------------------

test_global_interactive_creates_the_file_from_the_template() {
    __ask $'\n\n\n5\n\n\n\ny\n' --global

    assert_status 0
    assert_not_contains "$RUN_STDOUT" "Remote"
    assert_contains "$RUN_STDOUT" "Cache mode (default = writes, built-in)"
    assert_contains "$RUN_STDOUT" "Saved rclonex.conf"
    assert_contains "$(cat "$(__global_file)")" "# rclonex global defaults"
    assert_contains "$(cat "$(__global_file)")" 'MOUNT_CACHE_MODE="full"'
    assert_eq "rclonex.conf" "$(ls -A "$RCLONEX_CONFIG_DIR")"
}

test_global_interactive_fallback_is_built_in_even_when_set() {
    mkdir -p "$RCLONEX_CONFIG_DIR"
    printf 'MOUNT_CACHE_MAX_SIZE=5G\n' > "$(__global_file)"

    __ask $'\n\n\n\n\n\n\n' --global

    assert_status 0
    assert_contains "$RUN_STDOUT" "Cache max size (empty = 1G, built-in)"
    assert_contains "$RUN_STDOUT" "No changes"
}

test_global_set_unset_and_usage_errors() {
    rclonex_run edit --global --set MOUNT_CACHE_MODE=all
    assert_status 2
    assert_no_file "$(__global_file)"

    rclonex_run edit --global --unset MOUNT_CACHE_MODE
    assert_status 0
    assert_contains "$RUN_STDERR" "No changes"
    assert_eq "$(use_lib pairs && pair_global_template)" "$(cat "$(__global_file)")"

    rclonex_run edit --global --set MOUNT_CACHE_MAX_SIZE=2G
    assert_status 0
    assert_contains "$(cat "$(__global_file)")" 'MOUNT_CACHE_MAX_SIZE="2G"'

    rclonex_run edit --global --set MOUNT_VOL_NAME=x
    assert_status 2
    assert_contains "$RUN_STDERR" "Unknown key: MOUNT_VOL_NAME"

    __put_pair
    rclonex_run edit --global docs --set MOUNT_CACHE_MAX_SIZE=3G
    assert_status 2
    assert_contains "$RUN_STDERR" "takes no pair"

    rclonex_run edit -g --set MOUNT_CACHE_MAX_SIZE=4G
    assert_status 0
    assert_contains "$(cat "$(__global_file)")" 'MOUNT_CACHE_MAX_SIZE="4G"'
}

test_global_save_lists_active_services() {
    __put_pair
    __add_unit
    mock_reply systemctl.is-active 0 $'active\n'

    rclonex_run edit --global --set MOUNT_CACHE_MODE=full

    assert_status 0
    assert_contains "$RUN_STDERR" "Running services keep the old settings until restarted: docs"
}

test_global_schedule_change_lists_schedules_to_restart() {
    __put_pair
    mkdir -p "$RCLONEX_UNIT_DIR"
    printf '# Managed by rclonex\n# Kind: schedule\n' > "$RCLONEX_UNIT_DIR/rclonex-docs.timer"

    rclonex_run edit --global --set MOUNT_CACHE_MODE=full
    assert_status 0
    assert_not_contains "$RUN_STDERR" "Schedules keep"

    rclonex_run edit --global --set SCHEDULE_AC_POWER=true
    assert_status 0
    assert_contains "$(cat "$(__global_file)")" 'SCHEDULE_AC_POWER="true"'
    assert_contains "$RUN_STDERR" "Schedules keep the old settings until restarted: docs (run 'rclonex schedule restart <pair>' for each)"

    rclonex_run edit --global --set SCHEDULE=15m
    assert_status 2
    assert_contains "$RUN_STDERR" "Unknown key: SCHEDULE"
}

# --- copy and move sync modes (D48) -------------------------------------------

test_interactive_offers_copy_and_move_modes() {
    __put_pair

    # Keep REMOTE and LOCAL; mode 8 (move-pull); keep the filter and the
    # three schedule keys; save.
    __ask $'\n\n8\n\n\n\n\ny\n' docs

    assert_status 0
    assert_contains "$RUN_STDOUT" "5) copy-push"
    assert_eq $'REMOTE=od:\nLOCAL=/data/docs\nSYNC_MODE="move-pull"' "$(cat "$(__pair_file)")"
}

test_set_copy_or_move_sync_mode() {
    __put_pair

    rclonex_run edit docs --set SYNC_MODE=copy-push
    assert_status 0
    assert_contains "$(cat "$(__pair_file)")" 'SYNC_MODE="copy-push"'

    rclonex_run edit docs --set SYNC_MODE=copy
    assert_status 2
    assert_contains "$RUN_STDERR" "SYNC_MODE must be one of:"
    assert_contains "$(cat "$(__pair_file)")" 'SYNC_MODE="copy-push"'
}

# --- schedules (D80) ---------------------------------------------------------

__add_schedule() {
    mkdir -p "$RCLONEX_UNIT_DIR"
    printf '# Managed by rclonex\n# Kind: schedule\n' > "$RCLONEX_UNIT_DIR/rclonex-docs.service"
    printf '# Managed by rclonex\n# Kind: schedule\n' > "$RCLONEX_UNIT_DIR/rclonex-docs.timer"
}

test_set_schedule_keys_are_checked() {
    __put_docs $'REMOTE=od:\nLOCAL=/data/docs\nSYNC_MODE=push\n'

    rclonex_run edit docs --set SCHEDULE=45m
    assert_status 2
    assert_contains "$RUN_STDERR" "45m does not divide an hour or a day evenly"

    rclonex_run edit docs --set SCHEDULE_AC_POWER=yes
    assert_status 2

    rclonex_run edit docs --set SCHEDULE=15m --set SCHEDULE_AC_POWER=true
    assert_status 0
    assert_contains "$(cat "$(__pair_file)")" 'SCHEDULE="15m"'
    assert_not_contains "$RUN_STDERR" "schedule restart"
}

test_set_schedule_keys_on_a_mount_pair_is_usage_error() {
    __put_pair

    rclonex_run edit docs --set SCHEDULE=15m

    assert_status 2
    assert_contains "$RUN_STDERR" "SCHEDULE only applies to sync pairs"
}

test_with_a_schedule_removing_sync_mode_or_schedule_is_refused() {
    __put_docs $'REMOTE=od:\nLOCAL=/data/docs\nSYNC_MODE=push\nSCHEDULE=15m\n'
    __add_schedule

    rclonex_run edit docs --unset SYNC_MODE
    assert_status 1
    assert_contains "$RUN_STDERR" "[docs] has a schedule; run 'rclonex schedule disable docs' before removing SYNC_MODE"

    rclonex_run edit docs --unset SCHEDULE
    assert_status 1
    assert_contains "$RUN_STDERR" "before removing SCHEDULE"

    assert_contains "$(cat "$(__pair_file)")" "SCHEDULE=15m"
    __assert_no_temp_files
}

test_with_a_schedule_changes_warn() {
    __put_docs $'REMOTE=od:\nLOCAL=/data/docs\nSYNC_MODE=copy-push\nSCHEDULE=15m\n'
    __add_schedule
    mock_reply systemctl.is-active 0 $'active\n'

    rclonex_run edit docs --set SCHEDULE=1h
    assert_status 0
    assert_contains "$RUN_STDERR" "[docs] run 'rclonex schedule restart docs' to apply the new schedule"
    assert_not_contains "$RUN_STDERR" "service restart"

    rclonex_run edit docs --set SYNC_MODE=push
    assert_status 0
    assert_contains "$RUN_STDERR" "[docs] its schedule now runs push, which deletes extra files on the destination, without asking"
    assert_not_contains "$RUN_STDERR" "schedule restart"
}

test_adding_sync_mode_is_allowed_with_a_schedule_unit_kind() {
    __put_pair
    __add_schedule

    rclonex_run edit docs --set SYNC_MODE=push --set SCHEDULE=1d

    assert_status 0
}

test_interactive_schedule_keys_are_asked_for_sync_pairs() {
    __put_docs $'REMOTE=od:\nLOCAL=/data/docs\nSYNC_MODE=push\n'

    # keep REMOTE, LOCAL, mode, filter; schedule 30m, AC power true, no delay
    __ask $'\n\n\n\n30m\ntrue\n\ny\n' docs

    assert_status 0
    assert_contains "$RUN_STDOUT" "SCHEDULE: (unset) -> 30m"
    assert_contains "$(cat "$(__pair_file)")" $'SCHEDULE="30m"\nSCHEDULE_AC_POWER="true"'
}

test_interactive_mount_pair_drops_schedule_keys() {
    __put_docs $'REMOTE=od:\nLOCAL=/data/docs\nSYNC_MODE=push\nSCHEDULE=15m\n'

    # keep REMOTE, LOCAL; mode none; keep filter and the mount keys; save
    __ask $'\n\n1\n\n\n\n\n\n\ny\n' docs

    assert_status 0
    assert_not_contains "$RUN_STDOUT" "Schedule, e.g."
    assert_not_contains "$(cat "$(__pair_file)")" "SCHEDULE"
}

test_interactive_removing_sync_mode_with_a_schedule_is_asked_again() {
    __put_docs $'REMOTE=od:\nLOCAL=/data/docs\nSYNC_MODE=push\nSCHEDULE=15m\n'
    __add_schedule

    # mode none (refused), then keep push; keep the rest
    __ask $'\n\n1\n2\n\n\n\n\n' docs

    assert_status 0
    assert_contains "$RUN_STDOUT" "before removing SYNC_MODE"
    assert_contains "$RUN_STDOUT" "No changes"
}

main() {
    harness_main
}

main "$@"
