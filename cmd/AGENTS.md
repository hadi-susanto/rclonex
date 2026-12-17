# Command Development Guidelines

This directory contains the rclonex command scripts: the router `main.sh` and
one dedicated script per command (`list.sh`, `sync.sh`, `service.sh`, ...). A
command with actions may route each action to its own sub-command script
under `cmd/<command>/` (see Sub-commands), and a large command may split its
private helpers into part files there (see Command Parts).

The root `AGENTS.md` rules apply here too. This file adds the rules specific to
command scripts.

Each command provides a clear command-line interface, separates argument
parsing from validation, and keeps its main flow easy to follow.

## Script Header

Every command script starts with a Bash shebang followed immediately by strict
mode:

```bash
#!/usr/bin/env bash
set -euo pipefail
```

Command scripts are run through `exec bash` by the router, so they do not need
the executable bit. Every library they source must stay compatible with strict
mode.

Command scripts read the paths exported by the `rclonex` entrypoint
(`RCLONEX_ROOT`, `RCLONEX_CMD`, `RCLONEX_LIB`). They never compute the repo
root themselves.

## Command Structure

```bash
#!/usr/bin/env bash
set -euo pipefail

source "$RCLONEX_LIB/log.sh"
source ...

__parse_args() {
    ...
}

__validate_options() {
    ...
}

main() {
    local -A options=()
    local -a args=()

    __parse_args options args "$@" || return $?

    if (( options[HELP] )); then
        exec bash "$RCLONEX_CMD/help.sh" <command>
    fi

    __validate_options options args || return $?

    # Main command logic.
}

main "$@"
```

Execution order:

1. Source required libraries.
2. Define private command functions.
3. Parse command-line arguments.
4. Handle help.
5. Validate parsed options and arguments.
6. Execute the command logic.
7. Call `main "$@"`.

## Argument Parsing

Every command that accepts options or positional arguments defines a private
`__parse_args`. It receives its output variables by name:

```bash
__parse_args() {
    local options_name="$1"
    local args_name="$2"
    shift 2

    local -n options_ref="$options_name"
    local -n args_ref="$args_name"

    options_ref=(
        [DRY_RUN]=0
        [HELP]=0
        [YES]=0
    )
    args_ref=()

    while (( $# > 0 )); do
        case "$1" in
            --dry-run)
                options_ref[DRY_RUN]=1
                shift
                ;;

            -y | --yes)
                options_ref[YES]=1
                shift
                ;;

            -h | --help)
                options_ref[HELP]=1
                shift
                ;;

            --)
                shift
                args_ref+=("$@")
                break
                ;;

            -*)
                log_error "Unknown option: $1"

                return 2
                ;;

            *)
                args_ref+=("$1")
                shift
                ;;
        esac
    done
}
```

Initialize every option key with an explicit default (`0` for flags, `""` for
values) so later reads are safe under `set -u`.

Commands that run rclone for a pair (`sync`, `mount`) take a third array
name, `__parse_args options args extra_args "$@"`, and put every argument
after `--` there unchanged instead of into `args` (D53). They pass it on as
the extra array of `rclone_sync_args`/`rclone_mount_args`. Never pass
unknown options through implicitly.

An option that takes a value (`--remote R`) must check that the value exists
and does not start with `-`, and return 2 otherwise:

```bash
--remote)
    if (( $# < 2 )) || [[ "$2" == -* ]]; then
        log_error "Option --remote requires a value"

        return 2
    fi

    options_ref[REMOTE]="$2"
    shift 2
    ;;
```

Argument parsing is limited to:

* Recognizing options.
* Reading option values.
* Collecting positional arguments.
* Reporting malformed or unknown options.
* Populating the output arrays.

Argument parsing must not:

* Read pair files or rclone configuration.
* Call `rclone`, `systemctl`, or `fusermount`.
* Modify files.
* Perform the command operation.
* Mix validation rules with execution.

### Sub-actions and `CMD`

The router and any command with sub-actions store the selected action in
`options_ref[CMD]`. `service.sh` is one (`enable`, `disable`, `status`,
`restart`); it only picks the action and runs its sub-command (see
Sub-commands). Once `CMD` is set it must not be replaced:

```bash
enable | disable | status | restart)
    if [[ -n "${options_ref[CMD]}" ]]; then
        log_error "Only one action is allowed: ${options_ref[CMD]} or $1"

        return 2
    fi

    options_ref[CMD]="$1"
    shift
    ;;
```

## Option Validation

Every command with validation rules defines a private `__validate_options`.
It always takes both arrays, `__validate_options options args`, even when it
reads only one of them.

Validation runs after parsing and help handling, and before any operation:

```bash
__validate_options() {
    local options_name="$1"
    local args_name="$2"
    local -n options_ref="$options_name"
    local -n args_ref="$args_name"

    if (( ${#args_ref[@]} == 0 )); then
        log_error "Specify at least one pair"

        return 2
    fi

    if ! pair_valid_id "${args_ref[0]}"; then
        log_error "Invalid pair ID: ${args_ref[0]}"

        return 2
    fi
}
```

Validation handles rules such as:

* Required positional arguments and argument counts.
* Mutually exclusive or pointless option combinations.
* Missing option values.
* Enum-like values (`SYNC_MODE`, cache mode, service action).
* Pair ID format, and whether the pair exists (read-only lookups through
  `lib/pairs.sh` are allowed).
* **Confirmation without a terminal:** if the command will need a
  confirmation, stdin is not a TTY, and `-y` was not given, log an error and
  return 2 before doing any work.

Validation never performs the operation, writes files, or prompts. Usage
errors and unknown pairs return 2. A command that runs rclone through
`rclone_run` and sees it stopped by a signal (status 130 or 143) stops and
returns that status (D85, `sync`).

## Main Function

Every command script defines `main` and ends with `main "$@"`. Always pass
`"$@"` to `__parse_args`, and initialize the arrays explicitly:

```bash
local -A options=()
local -a args=()
```

Use guard clauses to keep the flow shallow, and propagate failures on
purpose:

```bash
sync_pair "$pair" "${options[DRY_RUN]}" || return $?
```

Do not rely on the incidental status of the last command unless it is the
intended result.

### Confirmation

Deciding when to ask is the command's job. The asking itself goes through
`lib/prompt.sh` (`ask_confirm`, `ask_text`, `ask_choice`). Never call `read`
directly in a command.

- Ask once, after validation and before the first change. Skip the prompt
  when `-y` or `--dry-run` is given.
- If `ask_confirm` returns non-zero (no or cancel), log a warning and
  return 1.
- If `ask_text`/`ask_choice` return 1 (cancel), stop and return 1. Validate
  each answer in the command and ask again when it's invalid.

### Multiple Targets

Commands that accept several pairs (`sync <pair>...`) process every pair even
when one fails. Log each failure, keep going, and return 1 at the end if any
pair failed.

## Output

- Logs (`log_*`) go to stderr.
- Data (tables, `--porcelain` rows, status) goes to stdout. `--porcelain`
  output is tab-separated, uncolored, and stable, so scripts can rely on it.
- Rendering is command-specific and stays in the command script. Reading and
  computing data belongs in `lib/`.

## Help Handling

All help text lives in `cmd/help.sh`.

- The router handles `rclonex`, `rclonex help [<command>]`,
  `rclonex -h|--help`, and `rclonex <command> help`, sending each to
  `help.sh`.
- A dedicated command handles `-h`/`--help` anywhere in its arguments by
  running `exec bash "$RCLONEX_CMD/help.sh" <command>` before validation, so
  help works without the otherwise required arguments.
- Showing help never performs an operation.

## Command Router

`main.sh` routes to dedicated scripts with `exec bash`. `exec` replaces the
router process, so signals and exit codes pass through and no extra shell
stays behind.

List every supported command explicitly. Never run a script just because its
file name matches the user's input. The grouped form is acceptable when each
command maps to a script of the same name:

```bash
case "${options[CMD]}" in
    help)
        exec bash "$RCLONEX_CMD/help.sh" "${args[@]}"
        ;;

    list | add | remove | edit | sync | mount | unmount | service | check)
        exec bash "$RCLONEX_CMD/${options[CMD]}.sh" "${args[@]}"
        ;;

    *)
        log_error "Unsupported command: ${options[CMD]}"

        return 2
        ;;
esac
```

Code after a successful `exec` never runs, so do not write
`exec bash ... || return $?`. A plain `exec` is enough. If `exec` itself fails,
the shell continues, `main` returns that non-zero status, and the script exits
with it.

The router may parse global options, choose the command, and handle the help
forms. It must not duplicate logic owned by a dedicated script.

## Private Functions

Command-specific helpers use the `__` prefix (`__parse_args`,
`__validate_options`, `__render_table`). Keep a helper in the command file
when it only organizes that command. Move it to `lib/` as soon as a second
command needs it, instead of copying it.

## Sub-commands

A command whose actions share little (`service enable|disable|status|restart`)
gives each action its own script, `cmd/<command>/<action>.sh` (D67). The
folder is named after the command.

* The command script (`cmd/service.sh`) is a router. Its `__parse_args`
  takes the first argument before `--` that is not an option as the action,
  stores it in `CMD`, and refuses a second action word, so a pair named like
  an action goes after `--`. It passes every other argument on unchanged and
  in order, `--` included, so an option may come before the action
  (`service --porcelain status`). `-h`/`--help` before the action, or no
  action, is handled by the router.
* `main` lists every action in its `case` and runs
  `exec bash "$RCLONEX_CMD/<command>/<action>.sh" "${args[@]}"`. The path is
  built only from a listed action, never from user input.
* A sub-command is a full command script: shebang, strict mode, its own
  libraries, `__parse_args` with only its own options, help (the command's
  help page, `exec bash "$RCLONEX_CMD/help.sh" <command>`),
  `__validate_options`, `main`, and `main "$@"`. Its header comment names
  the command line it implements and that it is started by the router.
* Code that two sub-commands need goes to `lib/`, as for two commands
  (for example `pair_require_kind`, `unit_require_manager`,
  `unit_journal_hint`). A sub-command never sources another one.
* A sub-command is run only by its router: `cmd/main.sh` never lists it.

## Command Parts

When a command script grows past what reads comfortably (around 500 lines)
and has separate modes, it may move each mode's helpers into a part file
under a folder named after the command, for example
`cmd/edit/interactive.sh` for `cmd/edit.sh`.

* The command script stays the entry point. It keeps `__parse_args`,
  `__validate_options`, `main`, and the flow every mode shares. There is no
  separate "shared" part.
* A part is sourced only by its own command, right after the libraries:

  ```bash
  # shellcheck source=cmd/edit/interactive.sh
  source "$RCLONEX_CMD/edit/interactive.sh"
  ```

* A part starts with `#!/usr/bin/env bash` (for tools) and a comment naming
  its command and what it relies on from it. It has no strict mode, sources
  nothing, and holds only function definitions: no top-level code, no
  globals, no `trap`.
* Its functions keep the `__` prefix and take their inputs as parameters. A
  part may call helpers its command defines, but never reads or writes the
  command's globals.
* A part is never shared between commands. Code a second command needs goes
  to `lib/`. The router never runs a part, because it only runs the commands
  it lists.
* A command folder holds either parts or sub-commands, never both.

## Return Codes

* `0`: the command succeeded.
* `1`: the operation failed, or the user declined a confirmation.
* `2`: invalid usage or arguments, an unknown pair, or a confirmation needed
  with no TTY and no `-y`.

Preserve a called function's status when the difference matters:

```bash
pair_load "$pair" pair_config || return $?
```

Translate a status only when the command API defines a different result:

```bash
if ! pair_exists "$pair"; then
    log_error "Unknown pair: $pair"

    return 2
fi
```

Helpers never call `exit`. They return a status to `main`, and the final
`main "$@"` turns it into the script's exit status.

## Command and Library Boundaries

A command script may:

* Parse user input and validate options.
* Choose the pairs and the operation.
* Ask for confirmation.
* Render command-specific output.
* Coordinate library calls.

Libraries hold the reusable work: parsing and validating pair files, finding
rclone and checking remotes, writing and querying units, logging, and colors.
Don't put general reusable logic in a command script, and don't put
command-specific argument parsing in a library.

## File Template

```bash
#!/usr/bin/env bash
set -euo pipefail

source "$RCLONEX_LIB/log.sh"
source "$RCLONEX_LIB/pairs.sh"
source "$RCLONEX_LIB/rclone.sh"

__parse_args() {
    local options_name="$1"
    local args_name="$2"
    shift 2

    local -n options_ref="$options_name"
    local -n args_ref="$args_name"

    options_ref=(
        [DRY_RUN]=0
        [HELP]=0
        [YES]=0
    )
    args_ref=()

    while (( $# > 0 )); do
        case "$1" in
            --dry-run)
                options_ref[DRY_RUN]=1
                shift
                ;;

            -y | --yes)
                options_ref[YES]=1
                shift
                ;;

            -h | --help)
                options_ref[HELP]=1
                shift
                ;;

            --)
                shift
                args_ref+=("$@")
                break
                ;;

            -*)
                log_error "Unknown option: $1"

                return 2
                ;;

            *)
                args_ref+=("$1")
                shift
                ;;
        esac
    done
}

__validate_options() {
    local options_name="$1"
    local args_name="$2"
    local -n options_ref="$options_name"
    local -n args_ref="$args_name"
    local pair

    if (( ${#args_ref[@]} == 0 )); then
        log_error "Specify at least one pair"

        return 2
    fi

    for pair in "${args_ref[@]}"; do
        if ! pair_exists "$pair"; then
            log_error "Unknown pair: $pair"

            return 2
        fi
    done

    if (( ! options_ref[YES] && ! options_ref[DRY_RUN] )) && [[ ! -t 0 ]]; then
        log_error "Confirmation required: run in a terminal or pass --yes"

        return 2
    fi
}

__run_for_pair() {
    local options_name="$1"
    local pair="$2"
    local -n options_ref="$options_name"
    local -A config=()

    pair_load "$pair" config || return $?
    ...
}

main() {
    local -A options=()
    local -a args=()
    local pair
    local failed=0

    __parse_args options args "$@" || return $?

    if (( options[HELP] )); then
        exec bash "$RCLONEX_CMD/help.sh" example
    fi

    __validate_options options args || return $?

    for pair in "${args[@]}"; do
        if ! __run_for_pair options "$pair"; then
            log_error "[$pair] Failed"
            failed=1
        fi
    done

    if (( failed )); then
        return 1
    fi
}

main "$@"
```
