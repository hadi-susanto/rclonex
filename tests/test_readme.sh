#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# Fills lines_name with every line of the README's ```bash blocks that starts
# with "rclonex " (D21).
# shellcheck disable=SC2178 # lines_ref is a nameref to the caller's array
__readme_commands() {
    local lines_name="$1"
    local -n lines_ref="$lines_name"
    local line
    local in_bash=0

    lines_ref=()

    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ "$line" == '```bash' ]]; then
            in_bash=1
        elif [[ "$line" == '```'* ]]; then
            in_bash=0
        elif (( in_bash )) && [[ "$line" == "rclonex "* ]]; then
            lines_ref+=("$line")
        fi
    done < "$RCLONEX_REPO_DIR/README.md"
}

# Resets config and units to the pairs the README's examples use. A line that
# adds a pair starts without that pair.
__baseline() {
    local line="$1"
    local -a words=()

    rm -rf -- "$RCLONEX_CONFIG_DIR" "$RCLONEX_UNIT_DIR"
    mkdir -p "$RCLONEX_CONFIG_DIR/pairs.d" "$HOME/Documents" "$HOME/Notes"
    rm -rf -- "$HOME/Photos"

    printf 'REMOTE=onedrive:Documents\nLOCAL=~/Documents\nSYNC_MODE=bisync\n' > "$RCLONEX_CONFIG_DIR/pairs.d/documents.conf"
    printf 'REMOTE=onedrive:Notes\nLOCAL=~/Notes\nSYNC_MODE=bisync\n' > "$RCLONEX_CONFIG_DIR/pairs.d/notes.conf"
    printf 'REMOTE=onedrive:Pictures\nLOCAL=~/Photos\n' > "$RCLONEX_CONFIG_DIR/pairs.d/photos.conf"

    read -ra words <<< "$line"

    if [[ "${words[1]:-}" == "add" && -n "${words[2]:-}" ]]; then
        rm -f -- "$RCLONEX_CONFIG_DIR/pairs.d/${words[2]}.conf"
    fi
}

test_every_readme_command_parses() {
    local -a lines=()
    local -a bad=()
    local line

    __readme_commands lines
    assert_eq 1 "$(( ${#lines[@]} >= 20 ))" "found only ${#lines[@]} rclonex lines in README.md"

    ln -s "$RCLONEX_REPO_DIR/rclonex" "$SANDBOX/bin/rclonex"
    mock_reply rclone.listremotes 0 $'onedrive:\n'

    # Each line runs without a terminal first. Only a line that then exits 2
    # (it needs a terminal to ask) runs again on one, answering "y": input a
    # command never reads makes script(1) wait 2 seconds before it exits.
    for line in "${lines[@]}"; do
        __baseline "$line"
        run_cmd timeout 20 bash -o pipefail -c "$line"

        if (( RUN_STATUS == 2 )); then
            __baseline "$line"
            run_tty $'y\n' timeout 20 bash -o pipefail -c "$line"
        fi

        if (( RUN_STATUS == 2 || RUN_STATUS == 124 )); then
            bad+=("status $RUN_STATUS: $line"$'\n'"$RUN_STDOUT")
        fi
    done

    if (( ${#bad[@]} > 0 )); then
        printf '%s\n' "${bad[@]}" >&2

        return 1
    fi
}

main() {
    harness_main
}

main "$@"
