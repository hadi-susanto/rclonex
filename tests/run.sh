#!/usr/bin/env bash
set -euo pipefail

# Test runner: tests/run.sh [file...]
#
# Runs every tests/test_*.sh (or only the given files), each in its own
# process group so the whole process tree of a test file can be stopped at once.
# Exit status: 0 all passed, 1 any failure, 2 usage error, 130 interrupted.

__tests_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
__tmp_root=""
__child_pid=""

# Stops the running test file (its whole process group) and removes the temp root.
# Called from the INT/TERM trap, which then exits 130.
__stop_all() {
    trap - INT TERM

    if [[ -n "$__child_pid" ]]; then
        kill -TERM -- "-$__child_pid" 2>/dev/null || kill -TERM "$__child_pid" 2>/dev/null || true
        { wait "$__child_pid"; } 2>/dev/null || true
        __child_pid=""
    fi

    __cleanup
    printf '\nInterrupted\n' >&2
}

__cleanup() {
    if [[ -n "$__tmp_root" && -d "$__tmp_root" ]]; then
        rm -rf -- "$__tmp_root"
    fi

    __tmp_root=""
}

__collect_files() {
    local files_name="$1"
    shift

    local -n files_ref="$files_name"
    local file

    files_ref=()

    if (( $# > 0 )); then
        for file in "$@"; do
            if [[ ! -f "$file" ]]; then
                printf 'No such test file: %s\n' "$file" >&2

                return 2
            fi

            files_ref+=("$file")
        done

        return 0
    fi

    for file in "$__tests_dir"/test_*.sh; do
        if [[ -f "$file" ]]; then
            files_ref+=("$file")
        fi
    done
}

__count_results() {
    local results_file="$1"
    local kind="$2"
    local count=0
    local line

    if [[ ! -f "$results_file" ]]; then
        printf '0'

        return 0
    fi

    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ "$line" == "$kind"* ]]; then
            count=$(( count + 1 ))
        fi
    done < "$results_file"

    printf '%s' "$count"
}

main() {
    local -a files=()
    local file
    local status
    local passed
    local failed
    local broken_files=0

    __collect_files files "$@" || return $?

    if (( ${#files[@]} == 0 )); then
        printf 'No test files found\n' >&2

        return 2
    fi

    __tmp_root="$(mktemp -d "${TMPDIR:-/tmp}/rclonex-tests.XXXXXX")"
    export RCLONEX_TEST_TMP="$__tmp_root"
    export RCLONEX_TEST_RESULTS="$__tmp_root/results"
    : > "$RCLONEX_TEST_RESULTS"

    for file in "${files[@]}"; do
        # Job control gives the test file its own process group, so an
        # interrupt can stop it and everything it started in one kill.
        # Unlike `setsid cmd &`, a job-control background job does not start
        # with SIGINT ignored, so tests can deliver SIGINT to nested runs.
        set -m
        bash "$file" </dev/null &
        __child_pid=$!
        set +m

        status=0
        wait "$__child_pid" || status=$?
        __child_pid=""

        if (( status > 128 )); then
            printf '%s stopped by a signal (status %s)\n' "${file##*/}" "$status" >&2
            __cleanup

            return 130
        fi

        if (( status != 0 )); then
            broken_files=$(( broken_files + 1 ))
        fi
    done

    passed="$(__count_results "$RCLONEX_TEST_RESULTS" pass)"
    failed="$(__count_results "$RCLONEX_TEST_RESULTS" fail)"

    printf '\n%s passed, %s failed\n' "$passed" "$failed"

    if (( failed > 0 )); then
        printf '\nFailed tests:\n'
        grep '^fail ' "$RCLONEX_TEST_RESULTS" | sed 's/^fail /  /' || true
    fi

    __cleanup

    if (( failed > 0 || broken_files > 0 )); then
        return 1
    fi
}

trap '__cleanup' EXIT
trap '__stop_all; exit 130' INT TERM

main "$@"
