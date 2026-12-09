# rclonex Agent Guidelines

## General Guidelines

- Use Bash with `#!/usr/bin/env bash`.
- Every executable script (`rclonex`, `install.sh`, `cmd/*.sh`) must enable strict mode immediately after the shebang using `set -euo pipefail`.
- Sourced libraries (`lib/*.sh`) must not change the caller's shell options. They must remain compatible with `set -euo pipefail`.
- Libraries must have a load-once guard (`__RCLONEX_<NAME>_LOADED`). Exception: private implementation libraries named `__<name>.sh` must not have a guard. They are sourced only by a single public loader that owns the guard and selects the implementation; callers must never source them directly.
- Quote variable expansions unless word splitting or pathname expansion is intentional.
- Use `1` and `0` for internal Boolean variables and associative-array options.
  Use `true` and `false` strings only for Boolean values originating from
  environment variables.
- Use guard clauses and avoid unnecessary nesting.
- Prefer small, readable validation appropriate for this project.
- The only non-interactive switch is `-y`/`--yes`. Do not add `NON_INTERACTIVE`-style environment overrides.
- Configuration files (`rclonex.conf`, `pairs.d/*.conf`) are parsed as data. Never `source` or `eval` them.
- Preserve unrelated user changes in the working tree.
- Prefer (( ... )) for arithmetic conditions and numeric boolean flags. Prefer [[ ... ]] for string comparisons, pattern matching, and filesystem tests.

## Safety

- Do not run `sudo`. rclonex is user-only and never needs it.
- Do not install packages, add APT repositories, or write under `/etc`, `/usr`, `/opt`, or other system directories.
- Do not touch the real `~/.config/rclonex`, `~/.config/systemd/user`, rclone config, or real remotes during validation.
- Do not run `rclone sync`, `rclone bisync`, or `rclone mount` against a real remote during validation.
- Prefer syntax checks, static analysis, mocks, temporary directories, and isolated test fixtures.
- Do not commit, push, merge, or modify unrelated files unless requested.

## Function Documentation

- Document public or reusable Bash functions with a concise comment block.
- Documentation should include, when applicable:
  - A short description
  - Parameters
  - Output written to stdout
  - Non-zero return behavior
- Do not document `return 0` when success is the function's only normal return behavior.
- Functions prefixed with `__` are private helpers.
- Private helpers do not require documentation when their purpose is clear from their name and implementation.
- Document a private helper when its behavior, parameters, output, or return codes are not obvious.

Example:

```bash
##
# pair_file_path <pair>
#
# Builds the configuration file path of a pair.
#
# Parameters:
#   pair    Pair ID.
#
# Output:
#   Prints the absolute pair file path.
#
# Returns:
#   1 when the pair ID is invalid.
#
pair_file_path() {
    ...
}
```

## Variable Scope and Function Parameters

* Prefer passing values to functions as parameters instead of relying on global variables.
* Keep global variable usage to a minimum. Use globals only when the value genuinely represents shared script state.
* When a global variable is intended for internal use only, prefix its name with `__` to indicate that it is private.
* Do not use a global variable merely to avoid passing a parameter.
* Prefer `local` variables inside functions unless the variable intentionally needs to affect a broader scope.

Prefer:

```bash
mount_pair() {
    local pair="$1"

    resolve_pair "$pair"
}
```

Instead of:

```bash
PAIR="documents"

mount_pair() {
    resolve_pair "$PAIR"
}
```

When internal shared state is unavoidable:

```bash
__cached_remotes=""

list_remotes() {
    if [[ -n "$__cached_remotes" ]]; then
        printf '%s\n' "$__cached_remotes"

        return 0
    fi

    ...
}
```

## Return and Exit Statements

Functions, including `main`, end with `return`, never `exit`. `exit` is
allowed only in top-level code outside any function, such as a guard in the
`rclonex` entrypoint or `install.sh` that runs before `main`. The script's
final `main "$@"` turns `main`'s status into the exit status.

Place a blank line before standalone `return` and `exit` statements when they follow another statement in the same block.

Correct:

```bash
if (( failed )); then
    log_error "Operation failed"

    return 1
fi
```

Incorrect:

```bash
if (( failed )); then
    log_error "Operation failed"
    return 1
fi
```

Compact guard expressions are allowed when they improve clarity:

```bash
pair_load "$pair" config || return $?
```

## Guard Clauses

Prefer guard clauses to reduce nesting and keep the main execution path easy to follow.

Use the || operator only for simple control-flow guard clauses that immediately execute return, continue, break, or exit.

If additional work is required (for example logging, cleanup, notifications, or any other statements), use an explicit if statement.

Example:

Allowed

```bash
pair_load "$pair" config || return $?
[[ -f "$file" ]] || continue
__parse_args options args "$@" || return $?
mkdir -p -- "$dir" || return $?
```

Prefer

```bash
if [[ -z "$sync_mode" ]]; then
    log_error "[$pair] SYNC_MODE is required for sync"

    return 1
fi

# Continue with the main logic.
```

Inside loops, prefer `continue` when it keeps the main processing path flat and clear:

```bash
for file in "${files[@]}"; do
    if [[ ! -f "$file" ]]; then
        continue
    fi

    parse_pair_file "$file"
    validate_pair "$file"
    print_pair "$file"
done
```

Do not introduce a guard clause when the conditional body contains only a single simple operation and the positive condition is easier to read directly.

Prefer:

```bash
for file in "${files[@]}"; do
    if [[ -f "$file" ]]; then
        parse_pair_file "$file"
    fi
done
```

Instead of:

```bash
for file in "${files[@]}"; do
    if [[ ! -f "$file" ]]; then
        continue
    fi

    parse_pair_file "$file"
done
```

The same principle applies outside loops. Do not use an early `return` solely to avoid nesting a single simple statement.

Prefer:

```bash
if (( dry_run )); then
    args+=(--dry-run)
fi
```

Instead of:

```bash
if (( ! dry_run )); then
    return 0
fi

args+=(--dry-run)
```

Use judgment based on readability rather than applying guard clauses mechanically.

## Error Handling

- Check failures from operations required for the command to succeed.
- Log a useful error before returning or exiting with a non-zero status.
- Do not log an error and then silently report success.
- Preserve meaningful exit codes: 0 success, 1 failure, 2 usage error or a required confirmation without a terminal and without `-y`.
- Optional operations may log a warning and continue when their failure does not invalidate the result.

## Shell Script Structure

All executable-style shell scripts should follow a consistent entry-point structure. For command scripts, `cmd/AGENTS.md` adds the full parse → help → validate → run flow and a file template.

* Define a `main()` function as the primary entry point.
* End the script with an explicit `main "$@"` call.
* Scripts that accept or route command-line arguments should define a private `__parse_args()` function before `main()`.
* `__parse_args()` should use an associative array to store parsed commands and options, and an indexed array for remaining positional arguments when applicable.
* Store the selected command in the `CMD` key.
* A command must not be replaced once `CMD` has been set. If parsing attempts to select another command, log an error and return `1`.
* Keep command dispatch explicit using a `case` statement in `main()`. Do not dynamically derive executable script paths from arbitrary command input.
* Scripts that do not accept command-line options or perform command routing may omit `__parse_args()`, but should still use the `main()` entry-point pattern.

Example structure:

```bash
__parse_args() {
    local -n options_ref="$1"
    local -n args_ref="$2"
    shift 2

    options_ref=(
        [CMD]=""
    )

    args_ref=()

    # Parse arguments...
}

main() {
    local -A options
    local -a args

    __parse_args options args "$@" || return $?

    case "${options[CMD]}" in
        # Explicit command handlers...
    esac
}

main "$@"
```

## Validation

After modifying Bash files:

- Run `bash -n` on every changed Bash script.
- Run ShellCheck when it is available. ShellCheck cannot follow namerefs: put
  `# shellcheck disable=SC2034,SC2178` with a reason directly above a function
  that writes through a nameref (or whose array is only used through one),
  adding `SC2153` when it misreads an option key as a misspelled variable,
  never as a file-wide or `.shellcheckrc` disable.
- Run `tests/run.sh` and add tests for new behavior (see `tests/AGENTS.md`).
  The runner's sandbox provides the mocks and temporary directories.
- Do not perform real syncs, mounts, or systemd changes as part of routine validation.
- Review the final diff for unrelated changes.
