# 01 — `feature/core`

Adds the skeleton every later step builds on: colors, logging, the entrypoint,
the router, and help. After this step, `rclonex`, `rclonex help` and
`rclonex --help` work. No pair commands exist yet.

## Files

| File | Change |
|---|---|
| `lib/color.sh` | new |
| `lib/log.sh` | new |
| `rclonex` | new, executable (`chmod +x`) |
| `cmd/main.sh` | new |
| `cmd/help.sh` | new |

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
| `log_error <message>...` | `[ERROR]` | red |
| `log_success <message>...` | `[ OK ]` | green |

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

## Behavior checks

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

Also: `bash -n` and `shellcheck -x` on all five files. `cmd/*.sh` do not need
the executable bit.
