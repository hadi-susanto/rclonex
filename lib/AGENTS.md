# Library Development Guidelines

This directory contains the reusable Bash libraries that rclonex command
scripts source: `color.sh`, `log.sh`, `prompt.sh` (with its private backends
`__prompt-basic.sh` and `__prompt-whiptail.sh`), `rclone.sh`, `pairs.sh`,
`systemd.sh`, `fuse.sh`, and `table.sh`.

The root `AGENTS.md` rules apply here too. This file adds the rules specific to
libraries.

Libraries expose coherent, narrowly scoped functions and must stay safe when
sourced by command scripts running in strict mode.

## Script Header

Every library starts with a Bash shebang, for consistency and so editors and
tools recognize it, even though it is only ever sourced:

```bash
#!/usr/bin/env bash
```

Libraries must not enable strict mode or change shell options. Do not add
`set -e`, `set -u`, `set -o pipefail`, `shopt`, `trap`, or `IFS` changes at
file scope. The calling script owns the shell's execution mode.

## Strict-Mode Compatibility

Libraries don't enable `set -euo pipefail`, but their functions must work in
callers that do. Handle every command that may legitimately fail.

Use a conditional:

```bash
if rclone_bin="$(command -v rclone)"; then
    ...
fi
```

Propagate explicitly:

```bash
__read_pair_file "$file" config || return $?
```

Capture an expected failure:

```bash
local status

if output="$(rclone listremotes 2>/dev/null)"; then
    :
else
    status=$?
    log_error "Failed to list rclone remotes"

    return "$status"
fi
```

Take particular care with:

* `grep` (returns 1 on no match)
* `read` (returns 1 at end of file, including a last line without a newline)
* `command -v`
* command substitutions
* pipelines under `pipefail`
* `systemctl --user is-enabled` / `is-active` (non-zero for normal states)
* arithmetic such as `(( count++ ))`, which fails when the value was 0

Return statuses on purpose rather than relying on the incidental status of the
last command.

## Double-Sourcing Guard

Every library has a guard right after the shebang, before it sources any other
library:

```bash
#!/usr/bin/env bash

if [[ -n "${__RCLONEX_PAIRS_LOADED:-}" ]]; then
    return 0
fi

readonly __RCLONEX_PAIRS_LOADED=1
```

The guard variable must:

* Be unique to the library: `__RCLONEX_<NAME>_LOADED`.
* Be safe under `set -u`.
* Be defined before another library is sourced.

Never use `exit` in a guard. A library always returns control to its caller.

### Exception: Private Backends

A library whose file name starts with `__` is a private backend, loaded only
by the one public loader library that selects it. A private backend has no
guard and no one-time environment checks, because its loader owns them. Only
that loader may source it. It still has the shebang, must not enable strict
mode, and documents its public functions.

The only private backends are `__prompt-basic.sh` and `__prompt-whiptail.sh`,
loaded by `prompt.sh` (see Prompt Library).

## Library Dependencies

A library sources its dependencies after its guard, using `$RCLONEX_LIB`
(exported by the `rclonex` entrypoint):

```bash
source "$RCLONEX_LIB/log.sh"
```

Dependency order is fixed. A library may only source libraries to its left:

```text
color.sh  →  log.sh  →  prompt.sh | rclone.sh | pairs.sh | systemd.sh | fuse.sh
```

- `color.sh` has no dependencies.
- `table.sh` depends only on `color.sh` (it sits beside `log.sh`).
- `log.sh` depends only on `color.sh`.
- `prompt.sh`, `rclone.sh`, `pairs.sh`, `systemd.sh`, and `fuse.sh` may use
  `log.sh` and `color.sh`, but not each other. If one needs another's result, the command
  passes it in as a parameter.
- Only command scripts source `prompt.sh`. No other library may source it.

Avoid unnecessary dependencies and circular imports. `install.sh` is
standalone and sources no library.

## Library Cohesion

Each library has one responsibility:

| Library | Owns | Never contains |
|---|---|---|
| `color.sh` | Color codes chosen from `NO_COLOR`, `FORCE_COLOR`, and the TTY of the given stream | Logging, output formatting |
| `log.sh` | `log_info`, `log_warn`, `log_error`, `log_success` to stderr | Prompts, tables |
| `prompt.sh` + backends | Choosing a backend and `ask_text`, `ask_confirm`, `ask_choice` | Deciding when to ask, validating answers, any rclone/pair/systemd logic |
| `rclone.sh` | Finding rclone and its version, remote existence (`listremotes`), reachability checks, building rclone argument arrays | Pair file parsing, systemd |
| `pairs.sh` | Config paths, pair ID rules, discovering `pairs.d`, parsing and validating pair files and `rclonex.conf`, merging defaults, writing new pair files | rclone calls, systemd |
| `table.sh` | Rendering tab-separated rows as an aligned table with a bold header on stdout | Data gathering, logging |
| `fuse.sh` | Finding `fusermount3`/`fusermount`, mount state (`mountpoint`, plus the mount table for stale mounts), unmounting and clearing stale mounts | rclone calls, pair parsing, systemd |
| `systemd.sh` | Unit paths and names, unit file writing and escaping, the ownership marker, enable/disable/state queries, daemon-reload, linger state | Pair parsing, rclone calls |

When a library starts serving unrelated purposes, split it, and update this
table and the dependency order.

## Prompt Library

`prompt.sh` is the public loader. It owns the guard, picks one backend when
it's sourced, and sources exactly that backend. Both backends define the same
functions with the same parameters and return codes, so commands never know
which one is active.

| Function | Basic backend | whiptail backend |
|---|---|---|
| `ask_text <prompt> <default> <result_name>` | `read -r -e -i` | `--inputbox` |
| `ask_confirm <prompt> [default]` (`default` is `1` or `0`, default `0`) | `[y/N]` or `[Y/n]` with `read` | `--yesno` (`--defaultno` when the default is `0`) |
| `ask_choice <prompt> <result_name> <item>...` | Numbered list, re-asks on invalid input | `--menu` |

Backend selection, decided once when `prompt.sh` is sourced:

1. `RCLONEX_PROMPT=basic` or `RCLONEX_PROMPT=whiptail` forces a backend. If
   whiptail is forced but not installed, log a warning and use basic. Any
   other value is a warning, and the automatic rule applies.
2. Otherwise use whiptail when `command -v whiptail` succeeds, stdin and
   stdout are TTYs, and `TERM` is set and not `dumb`.
3. Otherwise use basic.

Rules:

- **Sourcing never fails and never reads input.** A missing terminal is
  detected when a function is called, not when the library is loaded, so
  commands can source `prompt.sh` at the top and still run with `-y` in
  scripts. (This differs from SysKit, whose `prompt.sh` fails to load without
  a terminal.)
- **Return codes:** `ask_text`/`ask_choice` return 0 with the answer in the
  nameref and 1 when the user cancels (whiptail Esc or Cancel, Ctrl-D in
  basic). `ask_confirm` returns 0 for yes and 1 for no or cancel. Every
  function logs an error and returns 2 when stdin is not a TTY.
- **Never write to stdout.** The basic backend writes prompt text to stderr.
  whiptail draws on stdout and returns the answer on stderr, so the backend
  swaps the streams inside the function (`3>&1 1>&2 2>&3`) to capture the
  answer.
- **Answers come back only through the nameref**, never as printed text. The
  result variable is left unchanged on cancel.
- **No validation inside prompts.** The command checks the answer (pair ID,
  remote, path) and asks again when it's invalid.
- **Keep the user's whiptail colors:** no custom theme, and `NEWT_COLORS` is
  respected. Size dialogs from the terminal (`tput lines`/`tput cols`), with a
  fixed fallback.

## Behavior Rules

- **Never `source` or `eval` a configuration file.** `pairs.sh` reads it line
  by line as data and checks each key against an allowlist.
- **Only the prompt library reads user input.** `prompt.sh` and its backends
  are the only code that reads from the user. Deciding when to ask belongs to
  command scripts, and no other library prompts.
- **No `exit`.** Return a status to the caller.
- **Use stdout only for documented output.** Logs go to stderr. A function
  that returns structured data fills a nameref the caller passes (an
  associative array for one pair, an indexed array for a list) instead of
  printing text for the caller to parse.
- **Build command arguments as arrays.** For example, `rclone_mount_args
  <config_name> <args_name>` fills an array. Never build a command string and
  split it.
- **Respect the override variables** (`RCLONEX_CONFIG_DIR`, `RCLONEX_UNIT_DIR`)
  so tests can use temp directories.
- **Only modify files rclonex owns.** `systemd.sh` refuses to change or remove
  a unit without the `# Managed by rclonex` marker. `pairs.sh` never
  overwrites an existing pair file.

## Public and Private Functions

Functions meant for other scripts are public and named after their area
(`pair_*`, `rclone_*`, `unit_*`, `log_*`). Internal helpers use the `__`
prefix.

Keep the public API small. Extract private helpers when they make the
implementation clearer.

## Public Function Documentation

Document every public function right before its declaration, using the root
`AGENTS.md` format:

```bash
##
# pair_load <pair> <config_name>
#
# Parses a pair file, merges rclonex.conf defaults, and validates the result.
#
# Parameters:
#   pair           Pair ID.
#   config_name    Name of the associative array that receives the keys.
#
# Returns:
#   1 when the pair file is missing or invalid; errors are logged with
#   file:line.
#
pair_load() {
    local pair="$1"
    local config_name="$2"
    local -n config_ref="$config_name"

    ...
}
```

- Name parameters after the function's local variables, never `$1`/`$2`.
- For a nameref parameter, say which kind of array it expects.
- Omit `Parameters` when there are none, `Output` when nothing meaningful is
  printed, and `Returns` when the only status is 0.
- Document only non-zero statuses the function can really return.

## Sourcing Versus Execution

Libraries are only sourced. At file scope they must not:

* Call `main` or parse arguments.
* Run `rclone`, `systemctl`, or other external commands.
* Create or modify files or directories.
* Call `exit`.
* Assume they run in a separate process.

File scope is limited to the guard, sourcing dependencies, `readonly`
constants, and function definitions. Detect things lazily inside functions,
and cache in a private `__`-prefixed global only when repeated lookups would
be expensive (such as `rclone listremotes`).

## Variable Scope

Make function variables `local`. Use `readonly` for library constants. Change
globals only through a documented API, such as the private caches above.

Receive and return arrays through namerefs:

```bash
pair_list() {
    local pairs_name="$1"
    local -n pairs_ref="$pairs_name"

    pairs_ref=()
    ...
}
```

Give nameref locals a `_ref` suffix, and give other locals names that a
caller's array is unlikely to use, so a nameref never points at the
function's own variable.

## File Template

```bash
#!/usr/bin/env bash

if [[ -n "${__RCLONEX_EXAMPLE_LOADED:-}" ]]; then
    return 0
fi

readonly __RCLONEX_EXAMPLE_LOADED=1

source "$RCLONEX_LIB/log.sh"

##
# example_resolve <input>
#
# Resolves one value for the caller.
#
# Parameters:
#   input    Value to resolve.
#
# Output:
#   Prints the resolved value.
#
# Returns:
#   1 when the value cannot be resolved.
#
example_resolve() {
    local input="$1"
    local result

    if ! result="$(__example_lookup "$input")"; then
        log_error "Unable to resolve: $input"

        return 1
    fi

    printf '%s\n' "$result"
}

__example_lookup() {
    local input="$1"

    ...
}
```
