#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

__install() {
    run_cmd "$RCLONEX_REPO_DIR/install.sh" "$@"
}

test_fresh_install_creates_link_and_pairs_dir_then_is_idempotent() {
    __install --bin-dir "$HOME/bin"

    assert_status 0
    assert_eq "$RCLONEX_REPO_DIR/rclonex" "$(readlink -- "$HOME/bin/rclonex")"
    assert_eq 1 "$([[ -d "$RCLONEX_CONFIG_DIR/pairs.d" ]] && echo 1 || echo 0)" "pairs.d not created"
    assert_contains "$RUN_STDERR" "[ OK ] Installed $HOME/bin/rclonex"

    __install --bin-dir "$HOME/bin"

    assert_status 0
    assert_contains "$RUN_STDERR" "already installed"
}

test_bin_dir_defaults_to_env_then_local_bin() {
    RCLONEX_BIN_DIR="$HOME/envbin" __install
    assert_status 0
    assert_eq "$RCLONEX_REPO_DIR/rclonex" "$(readlink -- "$HOME/envbin/rclonex")"

    __install
    assert_status 0
    assert_eq "$RCLONEX_REPO_DIR/rclonex" "$(readlink -- "$HOME/.local/bin/rclonex")"
}

test_relative_bin_dir_is_resolved_to_an_absolute_path() {
    cd "$SANDBOX"

    __install --bin-dir rel/bin

    assert_status 0
    assert_eq "$RCLONEX_REPO_DIR/rclonex" "$(readlink -- "$SANDBOX/rel/bin/rclonex")"
    assert_contains "$RUN_STDERR" "Installed $SANDBOX/rel/bin/rclonex"
}

test_foreign_file_needs_force() {
    mkdir -p "$HOME/bin"
    printf 'other\n' > "$HOME/bin/rclonex"

    __install --bin-dir "$HOME/bin"

    assert_status 1
    assert_contains "$RUN_STDERR" "already exists (a file); pass --force"
    assert_eq other "$(cat -- "$HOME/bin/rclonex")"

    __install --bin-dir "$HOME/bin" --force

    assert_status 0
    assert_contains "$RUN_STDERR" "Replaced $HOME/bin/rclonex (a file)"
    assert_eq "$RCLONEX_REPO_DIR/rclonex" "$(readlink -- "$HOME/bin/rclonex")"
}

test_foreign_link_needs_force() {
    mkdir -p "$HOME/bin"
    ln -s /nowhere/rclonex "$HOME/bin/rclonex"

    __install --bin-dir "$HOME/bin"

    assert_status 1
    assert_contains "$RUN_STDERR" "(a link to /nowhere/rclonex)"

    __install --bin-dir "$HOME/bin" --force

    assert_status 0
    assert_eq "$RCLONEX_REPO_DIR/rclonex" "$(readlink -- "$HOME/bin/rclonex")"
}

test_directory_at_link_path_is_always_an_error() {
    mkdir -p "$HOME/bin/rclonex"

    __install --bin-dir "$HOME/bin" --force

    assert_status 1
    assert_contains "$RUN_STDERR" "is a directory"
}

test_existing_config_is_untouched_by_install_and_uninstall() {
    mkdir -p "$RCLONEX_CONFIG_DIR/pairs.d"
    printf 'REMOTE=od:x\n' > "$RCLONEX_CONFIG_DIR/pairs.d/x.conf"

    __install --bin-dir "$HOME/bin"
    assert_status 0
    assert_eq "REMOTE=od:x" "$(cat -- "$RCLONEX_CONFIG_DIR/pairs.d/x.conf")"

    __install --bin-dir "$HOME/bin" --uninstall
    assert_status 0
    assert_eq "REMOTE=od:x" "$(cat -- "$RCLONEX_CONFIG_DIR/pairs.d/x.conf")"
    assert_contains "$RUN_STDERR" "rm -r $RCLONEX_CONFIG_DIR"
}

test_uninstall_removes_only_this_repos_link() {
    __install --bin-dir "$HOME/bin"
    __install --bin-dir "$HOME/bin" --uninstall

    assert_status 0
    assert_contains "$RUN_STDERR" "[ OK ] Removed $HOME/bin/rclonex"
    assert_no_file "$HOME/bin/rclonex"

    ln -s /nowhere/rclonex "$HOME/bin/rclonex"
    __install --bin-dir "$HOME/bin" --uninstall

    assert_status 1
    assert_contains "$RUN_STDERR" "does not point to"
    assert_eq /nowhere/rclonex "$(readlink -- "$HOME/bin/rclonex")"
}

test_uninstall_without_link_is_fine_and_force_is_ignored() {
    __install --bin-dir "$HOME/bin" --uninstall --force

    assert_status 0
    assert_contains "$RUN_STDERR" "--force has no effect"
    assert_contains "$RUN_STDERR" "Not installed"
}

test_uninstall_lists_managed_units_and_warns_about_the_clone() {
    mkdir -p "$RCLONEX_UNIT_DIR"
    printf '# Managed by rclonex\n[Unit]\n' > "$RCLONEX_UNIT_DIR/rclonex-photos.service"
    printf '[Unit]\n' > "$RCLONEX_UNIT_DIR/rclonex-mine.service"
    __install --bin-dir "$HOME/bin"

    __install --bin-dir "$HOME/bin" --uninstall

    assert_status 0
    assert_contains "$RUN_STDERR" "break if $RCLONEX_REPO_DIR is deleted"
    assert_contains "$RUN_STDERR" "$RCLONEX_REPO_DIR/rclonex service disable photos"
    assert_not_contains "$RUN_STDERR" "disable mine"
    assert_file "$RCLONEX_UNIT_DIR/rclonex-photos.service"
}

test_missing_tools_and_path_only_warn() {
    mock_missing rclone fusermount3 fusermount

    __install --bin-dir "$HOME/bin"

    assert_status 0
    assert_contains "$RUN_STDERR" "$HOME/bin is not on PATH"
    assert_contains "$RUN_STDERR" "export PATH=\"$HOME/bin:\$PATH\""
    assert_contains "$RUN_STDERR" "rclone not found on PATH"
    assert_contains "$RUN_STDERR" "neither fusermount3 nor fusermount found"
}

test_no_warnings_when_everything_is_present() {
    PATH="$HOME/bin:$PATH" __install --bin-dir "$HOME/bin"

    assert_status 0
    assert_not_contains "$RUN_STDERR" "[WARN]"
}

test_installed_link_runs_from_another_directory() {
    __install --bin-dir "$HOME/bin"
    cd /

    run_cmd "$HOME/bin/rclonex" help

    assert_status 0
    assert_contains "$RUN_STDOUT" "Usage: rclonex <command>"
}

test_root_and_old_bash_are_refused() {
    # shellcheck source=install.sh
    source "$RCLONEX_REPO_DIR/install.sh"

    run_cmd __refuse_root 0
    assert_status 1
    assert_contains "$RUN_STDERR" "run without sudo"

    run_cmd __refuse_root 1000
    assert_status 0

    run_cmd __require_bash 4 3
    assert_status 1
    assert_contains "$RUN_STDERR" "Bash 4.4 or newer (found 4.3)"

    run_cmd __require_bash 3 2
    assert_status 1

    run_cmd __require_bash 4 4
    assert_status 0

    run_cmd __require_bash 5 0
    assert_status 0
}

test_usage_errors_and_help() {
    __install --bogus
    assert_status 2
    assert_contains "$RUN_STDERR" "Unknown option: --bogus"

    __install extra
    assert_status 2
    assert_contains "$RUN_STDERR" "takes no arguments"

    __install --bin-dir
    assert_status 2
    assert_contains "$RUN_STDERR" "--bin-dir requires a value"

    __install --help
    assert_status 0
    assert_contains "$RUN_STDOUT" "Usage: ./install.sh"
}

main() {
    harness_main
}

main "$@"
