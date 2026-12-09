# 01 — `feature/core`

Adds the skeleton every later step builds on: colors, logging, the entrypoint,
the router, help, and the test harness with CI. After this step, `rclonex`,
`rclonex help` and `rclonex --help` work, and `tests/run.sh` runs the suite.
No pair commands exist yet.

## Files

| File | Change |
|---|---|
| `lib/color.sh` | new |
| `lib/log.sh` | new |
| `rclonex` | new, executable (`chmod +x`) |
| `cmd/main.sh` | new |
| `cmd/help.sh` | new |
| `tests/run.sh` | new, executable: the test runner |
| `tests/lib/harness.sh` | new: sandbox, asserts, mock helpers |
| `tests/mocks/mock` | new, executable: generic mock |
| `tests/fixtures/*.sh` | new: fixture test files for the runner's own tests |
| `tests/test_*.sh` | new: `color`, `log`, `router`, `help`, `runner` |
| `tests/AGENTS.md` | new: test rules |
| `.github/workflows/ci.yml` | new: `shellcheck -x` and `tests/run.sh` |

## `lib/color.sh`

Guard: `__RCLONEX_COLOR_LOADED`. No dependencies.

| Function | Behavior |
|---|---|
| `color_enabled <fd>` | Returns 0 when output on `fd` should be colored. Rules, first match wins: `NO_COLOR` set and non-empty → 1. `FORCE_COLOR` set, non-empty and not `0` → 0. Otherwise `[[ -t fd ]]`. |
| `color_code <fd> <name>` | Prints the ANSI sequence for `name` (`red`, `green`, `yellow`, `blue`, `bold`, `dim`, `reset`), or nothing when `color_enabled fd` fails. Returns 1 for an unknown name. |

Notes:
- Keep the escape sequences in a `readonly` associative array at file scope.
- Do not detect anything at source time, because the TTY state is checked per
  call.

## `lib/log.sh`

Guard: `__RCLONEX_LOG_LOADED`. Sources `color.sh`.

| Function | Prefix | Color |
|---|---|---|
| `log_info <message>...` | `[INFO]` | blue |
| `log_warn <message>...` | `[WARN]` | yellow |
| `log_error <message>...` | `[ERR ]` | red |
| `log_success <message>...` | `[ OK ]` | green |

- All four prefixes are six characters wide, so messages line up.
- Everything goes to stderr. The color decision uses fd 2.
- Only the prefix is colored. The message is printed with `printf '%s'`, never
  as the format string, so a `%` in a path is safe.
- Multiple arguments are joined with spaces.
- Every function returns 0, so a `log_*` call never trips `set -e`.

## `rclonex` (entrypoint)

```bash
#!/usr/bin/env bash
set -euo pipefail

main() {
    RCLONEX_ROOT="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")"
    export RCLONEX_ROOT
    export RCLONEX_CMD="$RCLONEX_ROOT/cmd"
    export RCLONEX_LIB="$RCLONEX_ROOT/lib"

    exec bash "$RCLONEX_CMD/main.sh" "$@"
}

main "$@"
```

- It always overwrites the three variables, so values inherited from the
  environment are never trusted.
- It contains no other logic. It still uses `main()`, as the root `AGENTS.md`
  requires.

## `cmd/main.sh` (router)

`__parse_args options args "$@"`:

| Input | Result |
|---|---|
| none | `CMD=help` |
| `-h` / `--help` first | `CMD=help`, rest kept in `args` |
| any other `-*` first | `log_error "Unknown option: …"`, return 2 |
| a word | `CMD=<word>`, rest kept in `args` unchanged |

`main`:
1. If `CMD` is not `help` and `args[0]` is `help`, run
   `exec bash "$RCLONEX_CMD/help.sh" "$CMD"`. This handles the
   `rclonex <cmd> help` form.
2. Use an explicit `case`. In this step only `help` is routed; later steps
   add their commands. An unknown command logs
   `Unknown command: <cmd> (see 'rclonex help')` and returns 2.

## `cmd/help.sh`

- `help.sh` with no arguments prints the overview to stdout: usage line,
  command list with one-line descriptions, global notes (exit codes, `-y`,
  config dir, `NO_COLOR`).
- `help.sh <command>` prints that command's usage, options, and examples.
- An unknown command logs an error and returns 2.
- `help.sh -h`, `help.sh --help` and `help.sh help` print the section for
  `help` itself.
- This step documents only `help`. Each later branch adds the sections for
  its own commands and adds them to the overview.
- Keep each command's text in its own private function (`__help_sync`, …)
  selected by an explicit `case`.

## Test harness

Plain Bash with no framework, so the project still needs nothing beyond Bash
and coreutils. The full rules are in `tests/AGENTS.md`.

### Runner: `tests/run.sh [file...]`

- With no arguments it runs `tests/test_*.sh` in sorted order. With
  arguments it runs only the given files.
- Each test file runs as its own `bash` process, started as a job-control
  background job (`set -m`), so it has its own process group. The runner
  waits on it with `wait`, which a trapped signal interrupts at once.
  `setsid cmd &` is not used, because it starts the child with SIGINT
  ignored.
- It prints `ok`/`FAIL` per test and a summary.
- Exit status: 0 when every test passes, 1 on any failure, 2 for a missing
  file, 130 when interrupted.
- **Ctrl+C stops immediately:**
  - The runner traps `INT` and `TERM`. On either it sends TERM to the test
    file's whole process group (the file, its subshells, `sleep`s and mocks),
    removes its temp root, prints `Interrupted`, and exits 130.
  - Each test file also traps `INT`/`TERM` with `exit 130`.
  - A test file that exits 130 or dies from a signal also stops the run.
  - An `EXIT` trap always removes the temp root.
- Discovery is the non-recursive glob `tests/test_*.sh`, so
  `tests/fixtures/` never runs on its own.

### Harness: `tests/lib/harness.sh`

Sourced by each test file, which ends with `main() { harness_main; }` and
`main "$@"`.

- `harness_main` finds the `test_*` functions with `declare -F` and runs each
  one in its own subshell with `set -e`. The status is captured with `set +e`
  around the call, never inside `if` or `||`, because that would silently
  turn off `set -e` in the subshell.
- **Sandbox, fresh for every test:**
  - A temp `HOME`.
  - `XDG_CONFIG_HOME`, `XDG_CACHE_HOME`, `XDG_DATA_HOME`, `XDG_STATE_HOME`
    and `XDG_RUNTIME_DIR` unset.
  - `RCLONEX_CONFIG_DIR` and `RCLONEX_UNIT_DIR` inside the sandbox.
  - `NO_COLOR` and `FORCE_COLOR` unset.
  - `MOCK_LOG` and `MOCK_STATE` set.
  - A `bin/` first on `PATH` that links `tests/mocks/mock` as `rclone`,
    `systemctl`, `fusermount3`, `fusermount`, `loginctl` and `mountpoint`.
- **Helpers:**
  - `run_cmd <cmd>...` stores the output in `RUN_STDOUT`/`RUN_STDERR` and the
    status in `RUN_STATUS`.
  - `rclonex_run <args>...` calls `run_cmd` with the repo `rclonex`.
  - `assert_eq`, `assert_status`, `assert_contains`, `assert_not_contains`,
    `assert_file`, `assert_mock_log`, `assert_no_mock_calls`.
  - `mock_reply`, `mock_calls`.

### Mock: `tests/mocks/mock`

- It appends one line per call to `$MOCK_LOG`: the name it was called as,
  then its arguments quoted with `%q`.
- Its reply comes from `$MOCK_STATE/<name>.<word>.{out,err,status}`, where
  `<word>` is the first argument that does not start with `-` and contains
  no `/` (so `systemctl --user is-active …` uses `systemctl.is-active`). It
  falls back to `$MOCK_STATE/<name>.{out,err,status}`, and finally to an
  empty reply with status 0.
- Later steps configure the mock through these state files instead of
  writing new mocks.

### CI: `.github/workflows/ci.yml`

On push and pull request (ubuntu-latest): `shellcheck -x` on every script,
then `tests/run.sh`.

## Tests (`tests/test_router.sh`, `test_help.sh`, `test_log.sh`, `test_color.sh`, `test_runner.sh`)

| Run | Expect |
|---|---|
| `rclonex` | Overview on stdout, exit 0 |
| `rclonex help`, `rclonex -h`, `rclonex --help` | Same overview, exit 0 |
| `rclonex help help` and `rclonex help --help` | Help section, exit 0 |
| `rclonex --bogus` | Error on stderr, nothing on stdout, exit 2 |
| `rclonex bogus` | Unknown command, exit 2 |
| `rclonex help bogus` | Error, exit 2 |
| Via a symlink in another directory | Resolves `RCLONEX_ROOT` to the repo |
| `NO_COLOR=1` / `FORCE_COLOR=1` with stderr piped | No colors / colors in log prefixes |
| `RCLONEX_LIB=/tmp/evil rclonex` | Still uses the repo `lib/` |
| `log_*` | Six-character prefixes on stderr, stdout empty, `%s` in a message printed as-is, returns 0 under `set -e` |
| `color_enabled` | `NO_COLOR` wins over `FORCE_COLOR`; `FORCE_COLOR=0` does not force; otherwise the TTY of the fd decides. An unknown `color_code` name returns 1. |
| Runner: passing and failing fixtures | exit 0 and exit 1, with the failing test named, and later tests in the file still run. A missing file exits 2. |
| Runner: SIGINT or SIGTERM to its process group during a sleeping fixture | exits 130 within 3s, the next fixture never runs, and the temp root is removed |

Also: `bash -n` and `shellcheck -x` on every script. `cmd/*.sh` do not need
the executable bit.
