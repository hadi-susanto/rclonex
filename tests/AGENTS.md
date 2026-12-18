# Test Guidelines

The test suite is plain Bash with no framework. The root `AGENTS.md` rules
apply here too, including strict mode in executable scripts, `main()`, a blank
line before `return`, and `1`/`0` booleans. This file adds the rules for tests.

## Running

```bash
tests/run.sh                          # every tests/test_*.sh
tests/run.sh tests/test_router.sh     # one or more files
bash tests/test_router.sh             # one file without the runner
```

Exit status: 0 all passed, 1 any failure, 2 usage error, 130 interrupted.

**Ctrl+C stops the run immediately.** The runner starts each test file as a
job-control background job, so the file gets its own process group and does
not start with SIGINT ignored. On `INT` or `TERM` the runner kills that whole
group (the test file, its subshells, and anything they started), removes its
temp root, and exits 130. A test file that dies from a signal also stops the
run.

## Layout

| Path | Role |
|---|---|
| `tests/run.sh` | Runner |
| `tests/lib/harness.sh` | Sandbox, asserts, mock helpers. Sourced by every test file. |
| `tests/mocks/mock` | Generic mock, linked under every mocked name |
| `tests/test_<area>.sh` | One file per area (`router`, `log`, `pairs`, `sync`, …). `test_harness.sh` covers the harness helpers. |
| `tests/fixtures/` | Test files used by `test_runner.sh`. Discovery only looks at `tests/test_*.sh`, so these never run on their own. |

## Writing a test file

```bash
#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

test_help_prints_overview() {
    rclonex_run help

    assert_status 0
    assert_contains "$RUN_STDOUT" "Usage: rclonex"
}

main() {
    harness_main
}

main "$@"
```

- Every `test_*` function is a test. Name it after the behavior it checks.
  Private helpers inside a test file use the `__` prefix and are not run.
- Each test runs in its own subshell with `set -e`, so the first failing
  assert or command ends the test. Changes to variables, `cd`, and `export`
  never leak into the next test.
- A test that expects a non-zero status runs the command through `run_cmd`
  (or `rclonex_run`), then uses `assert_status`. Never let an expected
  failure trip `set -e`.

## Sandbox

Every test gets a fresh sandbox (`$SANDBOX`), created before it starts:

- `HOME=$SANDBOX/home`, with `XDG_CONFIG_HOME`, `XDG_CACHE_HOME`,
  `XDG_DATA_HOME`, `XDG_STATE_HOME`, and `XDG_RUNTIME_DIR` unset.
- `RCLONEX_CONFIG_DIR=$HOME/.config/rclonex`,
  `RCLONEX_UNIT_DIR=$HOME/.config/systemd/user`, and
  `RCLONEX_LOCK_DIR=$SANDBOX/locks`. `flock` is the real one; it only ever
  locks files in that directory.
- `NO_COLOR`, `FORCE_COLOR`, `RCLONEX_BIN_DIR`, `BASH_COMPLETION_USER_DIR`,
  `VISUAL`, `EDITOR`, and `RCLONEX_ROOT`/`RCLONEX_CMD`/`RCLONEX_LIB` unset.
- `RCLONEX_BASH_COMPLETION_FILE=$SANDBOX/bash_completion`, an empty file, so
  `install.sh` finds bash-completion whatever the host has.
- `TERM=xterm`, so readline draws long prompts the same way in every
  terminal and in CI (with `TERM` unset or `dumb` it cuts the start of a
  prompt wider than the line).
- `$SANDBOX/bin` first on `PATH`, linking `tests/mocks/mock` as `rclone`,
  `systemctl`, `fusermount3`, `fusermount`, `loginctl`, `mountpoint`,
  `systemd-analyze`, `notify-send`, and `journalctl`. `mountpoint` answers
  1 (not mounted) unless a test changes it. `systemd-analyze` prints
  nothing by default, so a calendar expression is accepted as written.
  `journalctl` prints nothing, so `log --last` finds no runs unless a test
  sets the reply of `journalctl.rclonex-<pair>.service`.
- `RCLONEX_MOUNTINFO_FILE=$SANDBOX/mountinfo`, an empty mount table, so a
  real stale mount never leaks in. `mock_stale_mount <dir>` adds a line that
  makes `dir` look stale (listed, while `mountpoint` fails).
- The working directory is `$SANDBOX`, and stdin is `/dev/null`.

**Never** reach the real tools, config, units, or remotes. If a test needs an
executable that is not mocked, add it to `HARNESS_MOCKS` in `harness.sh`.

## Mocks

`tests/mocks/mock` appends one line per call to `$MOCK_LOG`: the name it was
called as, followed by its arguments quoted with `%q`. For example:

```
systemctl --user enable --now rclonex-documents.service
rclone sync /home/u/My\ Documents onedrive:Documents
```

Set a reply with `mock_reply <key> <status> [stdout] [stderr]`:

- The key is the mock name (`rclone`) or the name plus its first word
  argument, meaning the first argument that does not start with `-` and
  contains no `/` (`rclone.listremotes`, `systemctl.is-active`).
- A reply for the word wins over the plain name. Without either, the mock
  prints nothing and exits 0.

Each call also records the mock's PID in `$MOCK_STATE/<name>.pid`, so a test
can check that a command `exec`ed into the mock. `mock_then <key> <other key>
<status>` adds a follow-up: after the mock answers `<key>`, the reply of
`<other key>` gets the new status (for example, `mock_then rclone.mount
mountpoint 0` makes the directory look mounted after `rclone mount`).

`mock_sleep <key> <seconds>` makes a reply wait first, like a long rclone
run. The mock creates `$MOCK_STATE/<key>.started` when the wait begins
(poll for it before sending a signal), and on SIGINT or SIGTERM appends
`INT` or `TERM` to `$MOCK_STATE/<name>.signals` and exits 130 or 143.
`test_sync.sh` starts `rclonex sync` as its own process group (`set -m`)
to send signals the way a terminal or `kill` does.

Assert on calls with `assert_mock_log <line>...` (the exact full log, in
order), `assert_no_mock_calls [name]`, or `mock_calls <name>`.

When a step needs more mock behavior, extend `tests/mocks/mock` through
state files. Do not write a second mock script.

## Helpers

| Helper | Purpose |
|---|---|
| `use_lib <name>...` | Export the `RCLONEX_*` paths and source `lib/<name>.sh` to test library functions directly |
| `run_cmd <cmd>...` | Run with stdin `/dev/null`. Sets `RUN_STDOUT`, `RUN_STDERR`, `RUN_STATUS`. Never fails. |
| `rclonex_run <args>...` | `run_cmd` on the repo's `rclonex` |
| `run_tty <input> <cmd>...` | Run on a pseudo-terminal (`script`), typing `input`. Output (stdout and stderr merged) goes to `RUN_STDOUT`, the status to `RUN_STATUS`. |
| `assert_eq <expected> <actual> [msg]` | Exact equality |
| `assert_status <n>` | Checks `RUN_STATUS`, and shows the captured output on failure |
| `assert_contains` / `assert_not_contains <text> <needle> [msg]` | Substring checks |
| `assert_file` / `assert_no_file <path>` | Existence checks |
| `assert_mock_log`, `assert_no_mock_calls`, `mock_calls`, `mock_reply`, `mock_then`, `mock_sleep` | Mock checks and setup (above) |
| `mock_missing <name>...` | Make executables unreachable, including a real one later on `PATH` (for "rclone missing" tests) |

TTY behavior is tested through `run_tty`, which uses a pseudo-terminal
(`script`), never by relying on the terminal running the suite.
