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

__edit() {
    run_tty "$1" "$RCLONEX_REPO_DIR/rclonex" edit docs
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
    assert_contains "$RUN_STDERR" "edit needs a terminal"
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

main() {
    harness_main
}

main "$@"
