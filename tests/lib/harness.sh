#!/usr/bin/env bash
#
# Test harness, sourced by every tests/test_*.sh file. It runs each test_*
# function in its own subshell inside a fresh sandbox (temp HOME, mocks first
# on PATH) and reports ok/FAIL. See tests/AGENTS.md.
#
# Unlike lib/*.sh, the harness owns the test process: it sets the INT/TERM
# trap so a test file stops at once when interrupted.

if [[ -n "${__RCLONEX_HARNESS_LOADED:-}" ]]; then
    return 0
fi

readonly __RCLONEX_HARNESS_LOADED=1

RCLONEX_TESTS_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
RCLONEX_REPO_DIR="$(cd -- "$RCLONEX_TESTS_DIR/.." && pwd -P)"
readonly RCLONEX_TESTS_DIR RCLONEX_REPO_DIR

# Executables replaced by tests/mocks/mock in every sandbox.
readonly -a HARNESS_MOCKS=(rclone systemctl fusermount3 fusermount loginctl mountpoint systemd-analyze notify-send journalctl)

# Results of the last run_cmd call.
RUN_STDOUT=""
RUN_STDERR=""
RUN_STATUS=0

# Sandbox of the current test (set inside the test's subshell).
SANDBOX=""

__harness_tmp=""
__harness_own_tmp=0

trap 'exit 130' INT TERM

##
# harness_main
#
# Runs every test_* function of the sourcing file, each in a subshell with
# `set -e` and a fresh sandbox, and prints one ok/FAIL line per test.
#
# Output:
#   Prints "ok   <file>::<test>" or "FAIL <file>::<test>" plus the test's
#   output for failures.
#
# Returns:
#   1 when a test failed or the file defines no tests.
#
harness_main() {
    local -a harness_tests=()
    local harness_file="${0##*/}"
    local harness_name
    local harness_status
    local harness_out
    local harness_failed=0

    __harness_init_tmp

    while read -r _ _ harness_name; do
        if [[ "$harness_name" == test_* ]]; then
            harness_tests+=("$harness_name")
        fi
    done < <(declare -F)

    if (( ${#harness_tests[@]} == 0 )); then
        printf 'FAIL %s: no test_* functions\n' "$harness_file"
        __harness_record fail "$harness_file"

        return 1
    fi

    for harness_name in "${harness_tests[@]}"; do
        harness_out="$__harness_tmp/$harness_file.$harness_name.out"

        # Never run the test inside `if` or `||`: that context silently
        # disables `set -e` within the subshell. The outer 2>/dev/null only
        # hides the shell's own "Terminated" notice when an interrupt kills
        # the subshell; the test's output goes to its file.
        set +e
        {
            (
                __harness_enter_sandbox "$harness_name"
                set -e
                "$harness_name"
            ) </dev/null >"$harness_out" 2>&1
        } 2>/dev/null
        harness_status=$?
        set -e

        if (( harness_status == 0 )); then
            printf 'ok   %s::%s\n' "$harness_file" "$harness_name"
            __harness_record pass "$harness_file::$harness_name"
            continue
        fi

        harness_failed=1
        printf 'FAIL %s::%s (status %s)\n' "$harness_file" "$harness_name" "$harness_status"
        sed 's/^/     | /' "$harness_out"
        __harness_record fail "$harness_file::$harness_name"
    done

    if (( harness_failed )); then
        return 1
    fi
}

##
# use_lib <name>...
#
# Exports the RCLONEX_* paths of the repo and sources lib/<name>.sh, so a
# test can call library functions directly.
#
# Parameters:
#   name    Library name without .sh, such as color or log.
#
use_lib() {
    local lib_name

    export RCLONEX_ROOT="$RCLONEX_REPO_DIR"
    export RCLONEX_CMD="$RCLONEX_REPO_DIR/cmd"
    export RCLONEX_LIB="$RCLONEX_REPO_DIR/lib"

    for lib_name in "$@"; do
        # shellcheck source=/dev/null
        source "$RCLONEX_LIB/$lib_name.sh"
    done
}

##
# run_cmd <command> [arg...]
#
# Runs a command or function with stdin from /dev/null and stores its stdout,
# stderr, and exit status in RUN_STDOUT, RUN_STDERR, and RUN_STATUS. Never
# fails itself.
#
# Parameters:
#   command    Command or function to run, followed by its arguments.
#
run_cmd() {
    local run_out="$SANDBOX/.run.out"
    local run_err="$SANDBOX/.run.err"

    RUN_STATUS=0
    "$@" </dev/null >"$run_out" 2>"$run_err" || RUN_STATUS=$?
    RUN_STDOUT="$(cat -- "$run_out")"
    RUN_STDERR="$(cat -- "$run_err")"
}

##
# run_tty <input> <command> [arg...]
#
# Runs a command on a pseudo-terminal through `script`, typing input into
# it. The terminal merges stdout and stderr, so everything shown ends up in
# RUN_STDOUT (carriage returns removed); RUN_STDERR is empty. RUN_STATUS is
# the command's exit status. Never fails itself.
#
# Parameters:
#   input      Keystrokes to type, such as $'y\n' or $'\004' for Ctrl-D.
#   command    Command to run, followed by its arguments.
#
run_tty() {
    local input="$1"
    shift

    local tty_command

    printf -v tty_command '%q ' "$@"

    RUN_STATUS=0
    RUN_STDERR=""
    RUN_STDOUT="$(printf '%s' "$input" | SHELL=/bin/bash script -qec "$tty_command" /dev/null 2>&1)" || RUN_STATUS=$?
    RUN_STDOUT="${RUN_STDOUT//$'\r'/}"
}

##
# rclonex_run [arg...]
#
# Runs the repo's rclonex entrypoint through run_cmd.
#
rclonex_run() {
    run_cmd "$RCLONEX_REPO_DIR/rclonex" "$@"
}

##
# assert_eq <expected> <actual> [message]
#
# Returns:
#   1 when the values differ; prints both to stderr.
#
assert_eq() {
    local expected="$1"
    local actual="$2"
    local message="${3:-values differ}"

    if [[ "$expected" == "$actual" ]]; then
        return 0
    fi

    __harness_fail "$message" "expected: $(printf '%q' "$expected")" "actual:   $(printf '%q' "$actual")"

    return 1
}

##
# assert_status <expected>
#
# Checks RUN_STATUS from the last run_cmd call.
#
# Returns:
#   1 when the status differs; prints the captured output to stderr.
#
assert_status() {
    local expected="$1"

    if [[ "$RUN_STATUS" == "$expected" ]]; then
        return 0
    fi

    __harness_fail "exit status differs" "expected: $expected" "actual:   $RUN_STATUS" \
        "stdout: $RUN_STDOUT" "stderr: $RUN_STDERR"

    return 1
}

##
# assert_contains <haystack> <needle> [message]
#
# Returns:
#   1 when needle is not a substring of haystack.
#
assert_contains() {
    local haystack="$1"
    local needle="$2"
    local message="${3:-text not found}"

    if [[ "$haystack" == *"$needle"* ]]; then
        return 0
    fi

    __harness_fail "$message" "missing: $(printf '%q' "$needle")" "in:      $(printf '%q' "$haystack")"

    return 1
}

##
# assert_not_contains <haystack> <needle> [message]
#
# Returns:
#   1 when needle is a substring of haystack.
#
assert_not_contains() {
    local haystack="$1"
    local needle="$2"
    local message="${3:-unexpected text found}"

    if [[ "$haystack" != *"$needle"* ]]; then
        return 0
    fi

    __harness_fail "$message" "found: $(printf '%q' "$needle")" "in:    $(printf '%q' "$haystack")"

    return 1
}

##
# assert_file <path>
#
# Returns:
#   1 when path is not an existing regular file.
#
assert_file() {
    local path="$1"

    if [[ -f "$path" ]]; then
        return 0
    fi

    __harness_fail "file missing" "path: $path"

    return 1
}

##
# assert_no_file <path>
#
# Returns:
#   1 when path exists.
#
assert_no_file() {
    local path="$1"

    if [[ ! -e "$path" && ! -L "$path" ]]; then
        return 0
    fi

    __harness_fail "path should not exist" "path: $path"

    return 1
}

##
# assert_mock_log [line...]
#
# Checks that the mock call log holds exactly the given lines, in order. Each
# line is "<name> <args quoted with %q>", as written by tests/mocks/mock.
#
# Returns:
#   1 when the log differs.
#
assert_mock_log() {
    local expected=""
    local actual

    if (( $# > 0 )); then
        expected="$(printf '%s\n' "$@")"
    fi

    actual="$(cat -- "$MOCK_LOG")"
    assert_eq "$expected" "$actual" "mock call log differs"
}

##
# assert_no_mock_calls [name]
#
# Checks that no mock (or no mock with the given name) was called.
#
# Returns:
#   1 when a matching call was logged.
#
# shellcheck disable=SC2120 # the mock name is optional
assert_no_mock_calls() {
    local name="${1:-}"
    local calls

    if [[ -n "$name" ]]; then
        calls="$(mock_calls "$name")"
    else
        calls="$(cat -- "$MOCK_LOG")"
    fi

    if [[ -z "$calls" ]]; then
        return 0
    fi

    __harness_fail "unexpected mock calls" "$calls"

    return 1
}

##
# mock_reply <key> <status> [stdout] [stderr]
#
# Sets what a mock answers. The key is a mock name (rclone) or a mock name
# and its first word argument (rclone.listremotes, systemctl.is-active).
#
# Parameters:
#   key       Mock name, optionally followed by .<word>.
#   status    Exit status the mock returns.
#   stdout    Text printed on stdout, without a trailing newline added.
#   stderr    Text printed on stderr, without a trailing newline added.
#
mock_reply() {
    local key="$1"
    local status="$2"
    local stdout="${3:-}"
    local stderr="${4:-}"

    printf '%s\n' "$status" > "$MOCK_STATE/$key.status"
    printf '%s' "$stdout" > "$MOCK_STATE/$key.out"
    printf '%s' "$stderr" > "$MOCK_STATE/$key.err"
}

##
# mock_sleep <key> <seconds>
#
# Makes the reply of <key> wait first, like a long rclone run. The mock
# creates $MOCK_STATE/<key>.started when the wait begins, and on SIGINT or
# SIGTERM appends INT or TERM to $MOCK_STATE/<name>.signals and exits 130
# or 143.
#
# Parameters:
#   key        Mock name, optionally followed by .<word>.
#   seconds    How long the mock waits.
#
mock_sleep() {
    local key="$1"
    local seconds="$2"

    printf '%s\n' "$seconds" > "$MOCK_STATE/$key.sleep"
}

##
# mock_stale_mount <dir>
#
# Makes dir look like a stale mount: listed in the sandbox mount table (with
# its parent resolved and the kernel's octal escapes) while mountpoint keeps
# failing. Clearing it through the fusermount mocks does not remove the line.
#
# Parameters:
#   dir    Absolute directory.
#
mock_stale_mount() {
    local stale_dir="$1"
    local stale_parent

    stale_parent="$(readlink -f -- "${stale_dir%/*}/")"
    stale_dir="${stale_parent%/}/${stale_dir##*/}"
    stale_dir="${stale_dir//\\/\\134}"
    stale_dir="${stale_dir// /\\040}"
    printf '265 33 0:63 / %s rw,nosuid,nodev - fuse.rclone od: rw\n' "$stale_dir" >> "$RCLONEX_MOUNTINFO_FILE"
}

##
# mock_then <key> <other_key> <status>
#
# Adds a follow-up to a reply: after the mock answers <key>, the reply of
# <other_key> gets the given status. Example: mock_then rclone.mount
# mountpoint 0 makes the directory look mounted after `rclone mount`.
#
# Parameters:
#   key          Reply key whose call triggers the follow-up.
#   other_key    Reply key whose status changes.
#   status       New exit status for other_key.
#
mock_then() {
    local key="$1"
    local other_key="$2"
    local status="$3"

    if [[ ! -e "$MOCK_STATE/$key.status" ]]; then
        printf '0\n' > "$MOCK_STATE/$key.status"
    fi

    printf '%s %s\n' "$other_key" "$status" >> "$MOCK_STATE/$key.then"
}

##
# mock_missing <name>...
#
# Makes executables unreachable, even when a real one sits later on PATH.
# Calling it again hides more names. The first call sets up the PATH:
# PATH becomes the sandbox mocks (minus the given names) followed by one
# directory of links to every other executable on the original PATH.
#
# Parameters:
#   name    Executable to hide, such as rclone.
#
mock_missing() {
    local -A missing_skip=()
    local -a missing_dirs=()
    local -a missing_links=()
    local missing_dir
    local missing_file
    local missing_name
    local missing_sys="$SANDBOX/sysbin"

    for missing_name in "$@" "${HARNESS_MOCKS[@]}"; do
        missing_skip[$missing_name]=1
    done

    for missing_name in "$@"; do
        rm -f -- "$SANDBOX/bin/$missing_name" "$missing_sys/$missing_name"
    done

    # A later call only hides more names in the directory built by the first.
    if [[ -d "$missing_sys" ]]; then
        return 0
    fi

    mkdir -p -- "$missing_sys"
    IFS=: read -ra missing_dirs <<< "$PATH"

    for missing_dir in "${missing_dirs[@]}"; do
        if [[ -z "$missing_dir" || "$missing_dir" == "$SANDBOX/bin" || ! -d "$missing_dir" ]]; then
            continue
        fi

        missing_links=()

        for missing_file in "$missing_dir"/*; do
            missing_name="${missing_file##*/}"

            if [[ -n "${missing_skip[$missing_name]:-}" || ! -x "$missing_file" || -d "$missing_file" ]]; then
                continue
            fi

            missing_skip[$missing_name]=1
            missing_links+=("$missing_file")
        done

        if (( ${#missing_links[@]} > 0 )); then
            ln -s -t "$missing_sys" -- "${missing_links[@]}"
        fi
    done

    export PATH="$SANDBOX/bin:$missing_sys"
}

##
# mock_calls <name>
#
# Output:
#   Prints the logged calls of one mock, one per line.
#
mock_calls() {
    local name="$1"
    local line

    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ "$line" == "$name" || "$line" == "$name "* ]]; then
            printf '%s\n' "$line"
        fi
    done < "$MOCK_LOG"
}

# Uses the runner's temp root when present, otherwise creates one that is
# removed when the test file exits (running a test file directly).
__harness_init_tmp() {
    if [[ -n "${RCLONEX_TEST_TMP:-}" && -d "${RCLONEX_TEST_TMP}" ]]; then
        __harness_tmp="$(mktemp -d "$RCLONEX_TEST_TMP/file.XXXXXX")"

        return 0
    fi

    __harness_tmp="$(mktemp -d "${TMPDIR:-/tmp}/rclonex-tests.XXXXXX")"
    __harness_own_tmp=1
    trap '__harness_cleanup' EXIT
}

__harness_cleanup() {
    if (( __harness_own_tmp )) && [[ -d "$__harness_tmp" ]]; then
        rm -rf -- "$__harness_tmp"
    fi
}

__harness_record() {
    local kind="$1"
    local name="$2"

    if [[ -n "${RCLONEX_TEST_RESULTS:-}" ]]; then
        printf '%s %s\n' "$kind" "$name" >> "$RCLONEX_TEST_RESULTS"
    fi
}

# Runs inside the test's subshell, so every change stays local to the test.
__harness_enter_sandbox() {
    local test_name="$1"
    local mock_name

    SANDBOX="$(mktemp -d "$__harness_tmp/$test_name.XXXXXX")"
    export SANDBOX
    export HOME="$SANDBOX/home"
    export RCLONEX_CONFIG_DIR="$HOME/.config/rclonex"
    export RCLONEX_UNIT_DIR="$HOME/.config/systemd/user"
    export RCLONEX_LOCK_DIR="$SANDBOX/locks"
    export MOCK_LOG="$SANDBOX/mock.log"
    export MOCK_STATE="$SANDBOX/mock"

    unset XDG_CONFIG_HOME XDG_CACHE_HOME XDG_DATA_HOME XDG_STATE_HOME XDG_RUNTIME_DIR
    unset NO_COLOR FORCE_COLOR RCLONEX_BIN_DIR VISUAL EDITOR BASH_COMPLETION_USER_DIR
    unset RCLONEX_ROOT RCLONEX_CMD RCLONEX_LIB

    # run_tty's terminal has no size, so readline takes the width from TERM.
    # With TERM unset or dumb (as in CI) it scrolls a prompt wider than the
    # line and cuts its start ("<...rclone, built-in):"), so pin a real one.
    export TERM=xterm

    mkdir -p -- "$HOME" "$SANDBOX/bin" "$MOCK_STATE"
    : > "$MOCK_LOG"

    for mock_name in "${HARNESS_MOCKS[@]}"; do
        ln -s -- "$RCLONEX_TESTS_DIR/mocks/mock" "$SANDBOX/bin/$mock_name"
    done

    # Nothing is mounted unless a test says so (the generic default is 0),
    # and the mount table is empty, so no real mount ever looks stale.
    printf '1\n' > "$MOCK_STATE/mountpoint.status"
    export RCLONEX_MOUNTINFO_FILE="$SANDBOX/mountinfo"
    : > "$RCLONEX_MOUNTINFO_FILE"

    # install.sh checks for bash-completion here instead of under /usr/share,
    # so the result does not depend on the host.
    export RCLONEX_BASH_COMPLETION_FILE="$SANDBOX/bash_completion"
    : > "$RCLONEX_BASH_COMPLETION_FILE"

    export PATH="$SANDBOX/bin:$PATH"
    cd -- "$SANDBOX"
}

__harness_fail() {
    local line

    printf 'assertion failed at %s:%s: %s\n' "${BASH_SOURCE[2]##*/}" "${BASH_LINENO[1]}" "$1" >&2
    shift

    for line in "$@"; do
        printf '  %s\n' "$line" >&2
    done
}
