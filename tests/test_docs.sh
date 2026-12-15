#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# Fills files_name with the user docs: README.md and docs/*.md, not the
# specs under docs/specs/ (D66).
# shellcheck disable=SC2178 # files_ref is a nameref to the caller's array
__doc_files() {
    local files_name="$1"
    local -n files_ref="$files_name"
    local file

    files_ref=("$RCLONEX_REPO_DIR/README.md")

    for file in "$RCLONEX_REPO_DIR"/docs/*.md; do
        if [[ -f "$file" ]]; then
            files_ref+=("$file")
        fi
    done
}

# Fills lines_name with every line of the user docs' ```bash blocks that
# starts with "rclonex " (D21).
# shellcheck disable=SC2178 # lines_ref is a nameref to the caller's array
__doc_commands() {
    local lines_name="$1"
    local -n lines_ref="$lines_name"
    local -a files=()
    local file
    local line
    local in_bash

    lines_ref=()
    __doc_files files

    for file in "${files[@]}"; do
        in_bash=0

        while IFS= read -r line || [[ -n "$line" ]]; do
            if [[ "$line" == '```bash' ]]; then
                in_bash=1
            elif [[ "$line" == '```'* ]]; then
                in_bash=0
            elif (( in_bash )) && [[ "$line" == "rclonex "* ]]; then
                lines_ref+=("$line")
            fi
        done < "$file"
    done
}

# Prints the GitHub anchor of a heading text: lowercase, characters other
# than letters, digits, spaces, "-", and "_" dropped, spaces turned into "-".
__anchor() {
    local text="${1,,}"

    text="${text//[^a-z0-9 _-]/}"
    printf '%s' "${text// /-}"
}

# Fills anchors_name (associative, anchor -> 1) with the anchors of a
# Markdown file's headings outside code blocks. A repeated heading gets
# "-1", "-2", ... like on GitHub.
# shellcheck disable=SC2034,SC2178 # anchors_ref is a nameref to the caller's array
__anchors() {
    local file="$1"
    local anchors_name="$2"
    local -n anchors_ref="$anchors_name"
    local -A seen=()
    local line
    local anchor
    local in_code=0

    anchors_ref=()

    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ "$line" == '```'* ]]; then
            in_code=$(( ! in_code ))
            continue
        fi

        if (( in_code )) || [[ ! "$line" =~ ^#{1,6}[[:space:]]+(.*)$ ]]; then
            continue
        fi

        anchor="$(__anchor "${BASH_REMATCH[1]}")"

        if [[ -n "${seen[$anchor]:-}" ]]; then
            anchors_ref["$anchor-${seen[$anchor]}"]=1
            seen[$anchor]=$(( seen[$anchor] + 1 ))
        else
            anchors_ref["$anchor"]=1
            seen[$anchor]=1
        fi
    done < "$file"
}

# Fills bad_name with every broken relative link of one doc, and adds the
# number of relative links checked to count_name.
# shellcheck disable=SC2178 # bad_ref and count_ref are namerefs
__check_links() {
    local file="$1"
    local bad_name="$2"
    local count_name="$3"
    local -n bad_ref="$bad_name"
    local -n count_ref="$count_name"
    local -A anchors=()
    local re='\]\(([^)[:space:]]+)\)'
    local line
    local rest
    local target
    local path
    local fragment
    local resolved
    local lineno=0
    local in_code=0

    while IFS= read -r line || [[ -n "$line" ]]; do
        lineno=$(( lineno + 1 ))

        if [[ "$line" == '```'* ]]; then
            in_code=$(( ! in_code ))
            continue
        fi

        if (( in_code )); then
            continue
        fi

        rest="$line"

        while [[ "$rest" =~ $re ]]; do
            target="${BASH_REMATCH[1]}"
            rest="${rest#*"${BASH_REMATCH[0]}"}"

            if [[ "$target" =~ ^[a-z]+: ]]; then
                continue
            fi

            count_ref=$(( count_ref + 1 ))
            path="${target%%#*}"
            fragment=""

            if [[ "$target" == *'#'* ]]; then
                fragment="${target#*#}"
            fi

            resolved="$file"

            if [[ -n "$path" ]]; then
                resolved="${file%/*}/$path"
            fi

            if [[ ! -e "$resolved" ]]; then
                bad_ref+=("${file#"$RCLONEX_REPO_DIR"/}:$lineno: missing file: $target")
                continue
            fi

            if [[ -z "$fragment" ]]; then
                continue
            fi

            __anchors "$resolved" anchors

            if [[ -z "${anchors[$fragment]:-}" ]]; then
                bad_ref+=("${file#"$RCLONEX_REPO_DIR"/}:$lineno: missing anchor: $target")
            fi
        done
    done < "$file"
}

# Resets config and units to the pairs the docs' examples use. A line that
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

test_every_doc_command_parses() {
    local -a lines=()
    local -a bad=()
    local line

    __doc_commands lines
    assert_eq 1 "$(( ${#lines[@]} >= 20 ))" "found only ${#lines[@]} rclonex lines in the docs"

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

test_relative_links_resolve() {
    local -a files=()
    local -a bad=()
    local file
    local count=0

    __doc_files files

    for file in "${files[@]}"; do
        __check_links "$file" bad count
    done

    assert_eq 1 "$(( count >= 20 ))" "found only $count relative links in the docs"

    if (( ${#bad[@]} > 0 )); then
        printf '%s\n' "${bad[@]}" >&2

        return 1
    fi
}

test_anchor_follows_github_rules() {
    assert_eq "extra-flags-on-every-run-rclone_arg" "$(__anchor "Extra flags on every run: \`RCLONE_ARG\`")"
    assert_eq "defaults-in-rclonexconf" "$(__anchor "Defaults in \`rclonex.conf\`")"
    assert_eq "mount-and-unmount" "$(__anchor 'mount and unmount')"
}

main() {
    harness_main
}

main "$@"
