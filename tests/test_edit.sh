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

# Creates an editor script. Each run appends its argument to editor.log and
# replaces the file with the next content from editor.<n> (1, 2, ...); a run
# without a content file leaves the file unchanged.
__make_editor() {
    local index=1
    local content

    for content in "$@"; do
        printf '%s' "$content" > "$SANDBOX/editor.$index"
        index=$(( index + 1 ))
    done

    cat > "$SANDBOX/editor" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "$SANDBOX/editor.log"
count=$(wc -l < "$SANDBOX/editor.log")
if [[ -f "$SANDBOX/editor.$count" ]]; then
    cat "$SANDBOX/editor.$count" > "${!#}"
fi
EOF
    chmod +x "$SANDBOX/editor"
    export EDITOR="$SANDBOX/editor"
}

# Edits docs in the editor (-e), typing $1 at later prompts.
__edit() {
    run_tty "$1" "$RCLONEX_REPO_DIR/rclonex" edit docs -e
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

test_valid_change_is_saved() {
    __put_pair
    __make_editor $'REMOTE=od:\nLOCAL=/data/docs\nSYNC_MODE=push\n'

    __edit ""

    assert_status 0
    assert_contains "$RUN_STDOUT" "Saved pair docs"
    assert_contains "$(cat "$(__pair_file)")" "SYNC_MODE=push"
    assert_not_contains "$(cat "$SANDBOX/editor.log")" "$(__pair_file)" "editor opened the real file"
    __assert_no_temp_files
}

test_no_change_reports_and_keeps_file() {
    __put_pair
    __make_editor

    __edit ""

    assert_status 0
    assert_contains "$RUN_STDOUT" "No changes"
    assert_eq "$__valid" "$(cat "$(__pair_file)")"$'\n'
    __assert_no_temp_files
}

test_invalid_change_discarded_on_no() {
    __put_pair
    __make_editor $'REMOTE=od:\nLOCAL=/\n'

    __edit $'n\n'

    assert_status 1
    assert_contains "$RUN_STDOUT" "LOCAL must not be /"
    assert_contains "$RUN_STDOUT" "Edit again? [Y/n]"
    assert_contains "$RUN_STDOUT" "Changes discarded"
    assert_eq "$__valid" "$(cat "$(__pair_file)")"$'\n'
    __assert_no_temp_files
}

test_invalid_change_can_be_fixed_by_editing_again() {
    __put_pair
    __make_editor $'BROKEN\n' $'REMOTE=od:\nLOCAL=/data/fixed\n'

    __edit $'y\n'

    assert_status 0
    assert_eq 2 "$(wc -l < "$SANDBOX/editor.log")"
    assert_contains "$(cat "$(__pair_file)")" "LOCAL=/data/fixed"
    __assert_no_temp_files
}

test_failing_editor_keeps_file() {
    __put_pair
    printf '#!/usr/bin/env bash\nexit 3\n' > "$SANDBOX/editor"
    chmod +x "$SANDBOX/editor"
    export EDITOR="$SANDBOX/editor"

    __edit ""

    assert_status 1
    assert_contains "$RUN_STDOUT" "Editor exited with status 3"
    assert_eq "$__valid" "$(cat "$(__pair_file)")"$'\n'
    __assert_no_temp_files
}

test_visual_wins_and_may_carry_arguments() {
    __put_pair
    __make_editor $'REMOTE=od:\nLOCAL=/data/visual\n'
    export VISUAL="$SANDBOX/editor --wait"
    export EDITOR=/nonexistent/editor

    __edit ""

    assert_status 0
    assert_contains "$(cat "$SANDBOX/editor.log")" "--wait "
    assert_contains "$(cat "$(__pair_file)")" "LOCAL=/data/visual"
}

test_missing_visual_falls_back_to_editor() {
    __put_pair
    __make_editor $'REMOTE=od:\nLOCAL=/data/editor\n'
    export VISUAL=/nonexistent/visual

    __edit ""

    assert_status 0
    assert_contains "$(cat "$(__pair_file)")" "LOCAL=/data/editor"
}

test_needs_a_terminal() {
    __put_pair
    __make_editor

    rclonex_run edit docs

    assert_status 2
    assert_contains "$RUN_STDERR" "edit needs a terminal to ask; use --set KEY=VALUE or --unset KEY"

    rclonex_run edit docs -e

    assert_status 2
    assert_contains "$RUN_STDERR" "edit -e needs a terminal for the editor"
    assert_no_file "$SANDBOX/editor.log"
}

test_unknown_pair_is_usage_error() {
    rclonex_run edit nope

    assert_status 2
    assert_contains "$RUN_STDERR" "Unknown pair: nope"
}

test_adding_sync_mode_with_a_unit_is_refused() {
    __put_pair
    mkdir -p "$RCLONEX_UNIT_DIR"
    printf '# Managed by rclonex\n' > "$RCLONEX_UNIT_DIR/rclonex-docs.service"
    __make_editor $'REMOTE=od:\nLOCAL=/data/docs\nSYNC_MODE=push\n'

    __edit $'n\n'

    assert_status 1
    assert_contains "$RUN_STDOUT" "Run 'rclonex service disable docs' before adding SYNC_MODE"
    assert_contains "$RUN_STDOUT" "Changes discarded"
    assert_eq "$__valid" "$(cat "$(__pair_file)")"$'\n'
}

test_saved_change_with_active_service_warns_to_restart() {
    __put_pair
    mkdir -p "$RCLONEX_UNIT_DIR"
    printf '# Managed by rclonex\n' > "$RCLONEX_UNIT_DIR/rclonex-docs.service"
    mock_reply systemctl.is-active 0 $'active\n'
    __make_editor $'REMOTE=od:\nLOCAL=/data/docs\nMOUNT_CACHE_MODE=full\n'

    __edit ""

    assert_status 0
    assert_contains "$RUN_STDOUT" "run 'rclonex service restart docs' to apply"
    assert_contains "$(cat "$(__pair_file)")" "MOUNT_CACHE_MODE=full"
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

    __ask $'\n\n2\n\ny\n' docs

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

test_interactive_invalid_file_points_to_the_editor() {
    __put_docs $'REMOTE=od:\nLOCAL=/data/docs\nBROKEN\n'

    __ask "" docs

    assert_status 1
    assert_contains "$RUN_STDOUT" "rclonex edit docs -e"
}

test_interactive_save_with_active_service_warns_to_restart() {
    __put_pair
    __add_unit
    mock_reply systemctl.is-active 0 $'active\n'

    __ask $'\n\n\n\nDrive\n\n\n\n\ny\n' docs

    assert_status 0
    assert_contains "$RUN_STDOUT" "run 'rclonex service restart docs' to apply"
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

    rclonex_run edit docs -e --set LOCAL=/a
    assert_status 2
    assert_contains "$RUN_STDERR" "cannot be combined"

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
    assert_eq $'REMOTE=od:\nLOCAL=/data/docs\nBROKEN' "$(cat "$(__pair_file)")"
}

# --- --global (D44, D45) -------------------------------------------------------

test_global_interactive_creates_the_file_from_the_template() {
    __ask $'\n5\n\n\n\ny\n' --global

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

    __ask $'\n\n\n\n\n' --global

    assert_status 0
    assert_contains "$RUN_STDOUT" "Cache max size (empty = 1G, built-in)"
    assert_contains "$RUN_STDOUT" "No changes"
}

test_global_editor_template_unchanged_creates_nothing() {
    __make_editor

    run_tty "" "$RCLONEX_REPO_DIR/rclonex" edit --global -e

    assert_status 0
    assert_contains "$RUN_STDOUT" "No changes"
    assert_no_file "$(__global_file)"
    assert_contains "$(cat "$SANDBOX/editor.log")" ".rclonex.conf.edit."
}

test_global_editor_change_is_validated_and_saved() {
    __make_editor $'MOUNT_CACHE_MODE=all\n' $'MOUNT_CACHE_MODE=off\n'

    run_tty $'y\n' "$RCLONEX_REPO_DIR/rclonex" edit --global -e

    assert_status 0
    assert_contains "$RUN_STDOUT" "MOUNT_CACHE_MODE must be"
    assert_eq "MOUNT_CACHE_MODE=off" "$(cat "$(__global_file)")"
}

test_global_set_unset_and_usage_errors() {
    rclonex_run edit --global --unset MOUNT_CACHE_MODE
    assert_status 0
    assert_contains "$RUN_STDERR" "No changes"
    assert_no_file "$(__global_file)"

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
}

test_global_save_lists_active_services() {
    __put_pair
    __add_unit
    mock_reply systemctl.is-active 0 $'active\n'

    rclonex_run edit --global --set MOUNT_CACHE_MODE=full

    assert_status 0
    assert_contains "$RUN_STDERR" "Running services keep the old settings until restarted: docs"
}

main() {
    harness_main
}

main "$@"
