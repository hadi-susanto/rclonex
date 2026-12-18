#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

__install() {
    run_cmd "$RCLONEX_REPO_DIR/install.sh" "$@"
}

# Sets up bootstrap mode: a copy of install.sh with no rclonex next to it,
# and stub git and ssh first on PATH, so nothing reaches the network. The git
# stub logs to $SANDBOX/git.log; "clone" copies the repo's entrypoint, cmd/,
# and lib/, and records the URL as the origin. SSH_REPLY sets what ssh prints.
__bootstrap_setup() {
    mkdir -p "$SANDBOX/dl" "$HOME/apps"
    cp "$RCLONEX_REPO_DIR/install.sh" "$SANDBOX/dl/install.sh"

    cat > "$SANDBOX/bin/git" <<EOF
#!/usr/bin/env bash
printf 'git %s\n' "\$*" >> "$SANDBOX/git.log"

case "\$1" in
    clone)
        dest="\${*: -1}"
        mkdir -p "\$dest/.git"
        cp -r "$RCLONEX_REPO_DIR/rclonex" "$RCLONEX_REPO_DIR/cmd" "$RCLONEX_REPO_DIR/lib" "$RCLONEX_REPO_DIR/completion" "\$dest/"
        printf '%s\n' "\${*: -2:1}" > "\$dest/.git/origin"
        ;;
    -C)
        dir="\$2"
        shift 2

        case "\$1" in
            config) cat -- "\$dir/.git/origin" 2>/dev/null ;;
            pull) exit "\${GIT_PULL_STATUS:-0}" ;;
        esac
        ;;
esac
EOF

    cat > "$SANDBOX/bin/ssh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "${SSH_REPLY:-git@github.com: Permission denied (publickey).}"
exit 1
EOF

    chmod +x "$SANDBOX/bin/git" "$SANDBOX/bin/ssh"
    : > "$SANDBOX/git.log"
}

__bootstrap() {
    run_cmd "$SANDBOX/dl/install.sh" "$@"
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

test_install_links_bash_completion_and_prints_the_zsh_line() {
    local link="$HOME/.local/share/bash-completion/completions/rclonex"

    __install --bin-dir "$HOME/bin"

    assert_status 0
    assert_eq "$RCLONEX_REPO_DIR/completion/rclonex.bash" "$(readlink -- "$link")"
    assert_contains "$RUN_STDERR" "[ OK ] Installed bash completion $link"
    assert_contains "$RUN_STDERR" "zsh: add fpath=($RCLONEX_REPO_DIR/completion \$fpath) before compinit"

    __install --bin-dir "$HOME/bin"

    assert_status 0
    assert_contains "$RUN_STDERR" "bash completion already installed: $link"
}

test_completion_dir_follows_bash_completion_user_dir_then_xdg_data_home() {
    XDG_DATA_HOME="$HOME/data" __install --bin-dir "$HOME/bin"

    assert_status 0
    assert_file "$HOME/data/bash-completion/completions/rclonex"

    BASH_COMPLETION_USER_DIR="$HOME/bc" __install --bin-dir "$HOME/bin2"

    assert_status 0
    assert_file "$HOME/bc/completions/rclonex"
}

test_foreign_completion_file_only_warns_and_force_replaces_it() {
    local dir="$HOME/.local/share/bash-completion/completions"

    mkdir -p "$dir"
    printf 'mine\n' > "$dir/rclonex"

    __install --bin-dir "$HOME/bin"

    assert_status 0
    assert_contains "$RUN_STDERR" "$dir/rclonex already exists (a file); pass --force"
    assert_eq mine "$(cat -- "$dir/rclonex")"

    __install --bin-dir "$HOME/bin" --force

    assert_status 0
    assert_contains "$RUN_STDERR" "Replaced $dir/rclonex (a file)"
    assert_eq "$RCLONEX_REPO_DIR/completion/rclonex.bash" "$(readlink -- "$dir/rclonex")"
}

test_missing_bash_completion_package_prints_the_source_line() {
    RCLONEX_BASH_COMPLETION_FILE="$SANDBOX/none" __install --bin-dir "$HOME/bin"

    assert_status 0
    assert_contains "$RUN_STDERR" "bash-completion not found"
    assert_contains "$RUN_STDERR" "source $RCLONEX_REPO_DIR/completion/rclonex.bash"
}

test_uninstall_removes_the_completion_link_and_keeps_a_foreign_one() {
    local link="$HOME/.local/share/bash-completion/completions/rclonex"

    __install --bin-dir "$HOME/bin"
    __install --bin-dir "$HOME/bin" --uninstall

    assert_status 0
    assert_contains "$RUN_STDERR" "[ OK ] Removed $link"
    assert_contains "$RUN_STDERR" "completion to fpath, remove that line"
    assert_no_file "$link"

    ln -s /nowhere/completion/rclonex.bash "$link"
    __install --bin-dir "$HOME/bin" --uninstall

    assert_status 0
    assert_contains "$RUN_STDERR" "$link does not point into an rclonex clone"
    assert_eq /nowhere/completion/rclonex.bash "$(readlink -- "$link")"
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
    assert_contains "$RUN_STDERR" "does not point into an rclonex clone"
    assert_eq /nowhere/rclonex "$(readlink -- "$HOME/bin/rclonex")"
}

test_uninstall_without_link_is_fine_and_force_is_ignored() {
    __install --bin-dir "$HOME/bin" --uninstall --force

    assert_status 0
    assert_contains "$RUN_STDERR" "--force and --branch have no effect"
    assert_contains "$RUN_STDERR" "Not installed"
}

test_uninstall_lists_managed_units_and_warns_about_the_clone() {
    mkdir -p "$RCLONEX_UNIT_DIR"
    printf '# Managed by rclonex\n[Unit]\n' > "$RCLONEX_UNIT_DIR/rclonex-photos.service"
    printf '[Unit]\n' > "$RCLONEX_UNIT_DIR/rclonex-mine.service"
    printf '# Managed by rclonex\n# Kind: schedule\n' > "$RCLONEX_UNIT_DIR/rclonex-docs.service"
    printf '# Managed by rclonex\n# Kind: notify\n' > "$RCLONEX_UNIT_DIR/rclonex-notify@.service"
    __install --bin-dir "$HOME/bin"

    __install --bin-dir "$HOME/bin" --uninstall

    assert_status 0
    assert_contains "$RUN_STDERR" "break if $RCLONEX_REPO_DIR is deleted"
    assert_contains "$RUN_STDERR" "$RCLONEX_REPO_DIR/rclonex service disable photos"
    assert_contains "$RUN_STDERR" "$RCLONEX_REPO_DIR/rclonex schedule disable docs"
    assert_not_contains "$RUN_STDERR" "disable mine"
    assert_not_contains "$RUN_STDERR" "notify@"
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

    __install --dir ""
    assert_status 2
    assert_contains "$RUN_STDERR" "--dir requires a value"

    __install --help
    assert_status 0
    assert_contains "$RUN_STDOUT" "./install.sh [OPTIONS]"
}

test_bootstrap_clones_over_https_into_dot_rclonex() {
    __bootstrap_setup
    cd "$HOME/apps"

    __bootstrap --bin-dir "$HOME/bin"

    assert_status 0
    assert_eq "git clone -- https://github.com/hadi-susanto/rclonex.git $HOME/apps/rclonex" "$(grep clone "$SANDBOX/git.log")"
    assert_eq "$HOME/apps/rclonex/rclonex" "$(readlink -- "$HOME/bin/rclonex")"
    assert_contains "$RUN_STDERR" "cloning over HTTPS"
    assert_contains "$RUN_STDERR" "rclonex runs from $HOME/apps/rclonex"

    cd /
    run_cmd "$HOME/bin/rclonex" help
    assert_status 0
}

test_bootstrap_uses_ssh_when_github_accepts_the_key_and_passes_branch() {
    __bootstrap_setup
    export SSH_REPLY="Hi someone! You've successfully authenticated, but GitHub does not provide shell access."

    __bootstrap --dir "$HOME/apps/rx" --branch dev --bin-dir "$HOME/bin"

    assert_status 0
    assert_eq "git clone --branch dev -- git@github.com:hadi-susanto/rclonex.git $HOME/apps/rx" "$(grep clone "$SANDBOX/git.log")"
    assert_contains "$RUN_STDERR" "cloning over SSH"
}

test_bootstrap_takes_dir_and_branch_from_the_environment() {
    __bootstrap_setup

    RCLONEX_DIR="$HOME/apps/env" RCLONEX_BRANCH=next __bootstrap --bin-dir "$HOME/bin"

    assert_status 0
    assert_contains "$(cat "$SANDBOX/git.log")" "git clone --branch next -- https://github.com/hadi-susanto/rclonex.git $HOME/apps/env"
}

test_bootstrap_updates_an_existing_clone_and_ignores_branch() {
    __bootstrap_setup
    __bootstrap --dir "$HOME/apps/rclonex" --bin-dir "$HOME/bin"
    : > "$SANDBOX/git.log"

    __bootstrap --dir "$HOME/apps/rclonex" --bin-dir "$HOME/bin" --branch dev

    assert_status 0
    assert_contains "$(cat "$SANDBOX/git.log")" "git -C $HOME/apps/rclonex pull --ff-only"
    assert_not_contains "$(cat "$SANDBOX/git.log")" "git clone"
    assert_contains "$RUN_STDERR" "--branch is ignored for an existing clone"
    assert_contains "$RUN_STDERR" "already installed"

    export GIT_PULL_STATUS=1
    __bootstrap --dir "$HOME/apps/rclonex" --bin-dir "$HOME/bin"
    assert_status 1
    assert_contains "$RUN_STDERR" "Cannot update $HOME/apps/rclonex"
}

test_bootstrap_refuses_a_path_that_is_not_an_rclonex_clone() {
    __bootstrap_setup
    mkdir -p "$HOME/apps/rclonex"
    printf 'mine\n' > "$HOME/apps/rclonex/notes.txt"
    cd "$HOME/apps"

    __bootstrap --bin-dir "$HOME/bin"

    assert_status 1
    assert_contains "$RUN_STDERR" "$HOME/apps/rclonex exists and is not an rclonex clone"
    assert_eq "" "$(grep -E 'git clone|pull' "$SANDBOX/git.log" || true)"
    assert_eq mine "$(cat "$HOME/apps/rclonex/notes.txt")"
}

test_bootstrap_without_git_fails_with_a_hint() {
    __bootstrap_setup
    rm -f "$SANDBOX/bin/git"
    mock_missing git

    __bootstrap --bin-dir "$HOME/bin"

    assert_status 1
    assert_contains "$RUN_STDERR" "git is required"
    assert_contains "$RUN_STDERR" "sudo apt install git"
}

test_bootstrap_runs_when_piped_into_bash() {
    __bootstrap_setup
    cd "$HOME/apps"

    # shellcheck disable=SC2016 # $1 and $2 expand in the inner shell
    run_cmd bash -c 'bash -s -- --bin-dir "$1" < "$2"' _ "$HOME/bin" "$SANDBOX/dl/install.sh"

    assert_status 0
    assert_eq "$HOME/apps/rclonex/rclonex" "$(readlink -- "$HOME/bin/rclonex")"
}

test_bootstrap_uninstall_finds_the_clone_through_the_link() {
    __bootstrap_setup
    __bootstrap --dir "$HOME/apps/rclonex" --bin-dir "$HOME/bin"
    cd /

    __bootstrap --bin-dir "$HOME/bin" --uninstall

    assert_status 0
    assert_no_file "$HOME/bin/rclonex"
    assert_contains "$RUN_STDERR" "rm -r $HOME/apps/rclonex"
    assert_file "$HOME/apps/rclonex/rclonex"
}

test_uninstall_refuses_a_link_into_a_directory_that_is_not_a_clone() {
    __bootstrap_setup
    mkdir -p "$HOME/other" "$HOME/bin"
    printf '#!/bin/sh\n' > "$HOME/other/rclonex"
    ln -s "$HOME/other/rclonex" "$HOME/bin/rclonex"

    __bootstrap --bin-dir "$HOME/bin" --uninstall

    assert_status 1
    assert_contains "$RUN_STDERR" "does not point into an rclonex clone"
    assert_file "$HOME/bin/rclonex"
}

test_local_mode_ignores_dir_and_branch() {
    __install --bin-dir "$HOME/bin" --dir "$HOME/elsewhere" --branch dev

    assert_status 0
    assert_contains "$RUN_STDERR" "--dir and --branch are ignored: using the clone at $RCLONEX_REPO_DIR"
    assert_eq "$RCLONEX_REPO_DIR/rclonex" "$(readlink -- "$HOME/bin/rclonex")"
}

main() {
    harness_main
}

main "$@"
