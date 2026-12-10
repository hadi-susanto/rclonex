# 02 — `feature/pairs`

Adds the pair file format and its parser, the prompt library with the basic
backend, and the `list`, `add` and `edit` commands. `remove` moves to step 4b
(decision D4), because it has to check mount and unit state.

## Files

| File | Change |
|---|---|
| `lib/pairs.sh` | new |
| `lib/prompt.sh` | new (loads only the basic backend for now) |
| `lib/__prompt-basic.sh` | new |
| `cmd/list.sh`, `cmd/add.sh`, `cmd/edit.sh` | new |
| `cmd/main.sh`, `cmd/help.sh` | route and document `list`, `add`, `edit` |
| `AGENTS.md`, `cmd/AGENTS.md`, `lib/AGENTS.md` | rename `load_pair` to `pair_load` in the examples (D1) |
| `CLAUDE.md` | record the parser details and the decisions below |

## `lib/pairs.sh`

Guard: `__RCLONEX_PAIRS_LOADED`. Sources `log.sh`. It never calls rclone or
systemctl.

### Paths and IDs

| Function | Behavior |
|---|---|
| `pair_config_dir` | Prints `$RCLONEX_CONFIG_DIR`, else `${XDG_CONFIG_HOME:-$HOME/.config}/rclonex` |
| `pair_valid_id <pair>` | 0 when `pair` matches `^[A-Za-z0-9][A-Za-z0-9_-]*$` |
| `pair_file <pair>` | Prints `<config_dir>/pairs.d/<pair>.conf`. Returns 1 for an invalid ID. |
| `pair_exists <pair>` | 0 when the ID is valid and its file is a regular file and not a symlink |
| `pair_list <pairs_name>` | Fills an indexed array with the sorted IDs of loadable pair files: `*.conf`, regular, not a symlink, not a dotfile, valid ID. Files that are skipped are not reported here (`check` reports them). A missing `pairs.d` gives an empty list. |

### Parsing

`__pair_parse_file <file> <config_name> <allowed_keys_name>` reads the file
line by line with `while IFS= read -r line || [[ -n "$line" ]]`, which keeps a
last line that has no newline. It **never** sources or evals the file.

| Line | Rule |
|---|---|
| empty or whitespace only | skipped |
| `^[[:space:]]*#` | comment, skipped |
| `KEY=value` | `KEY` matches `^[A-Z][A-Z0-9_]*$`. Nothing may come before `KEY` and no whitespace is allowed around `=`. |
| `value` unquoted | The rest of the line with trailing whitespace trimmed. It must not start with `"` or `'`. |
| `"value"` / `'value'` | Must close with the same quote, followed only by trailing whitespace. No escapes. The value may not contain its own quote character. |
| `\r` anywhere | malformed (tell the user to convert CRLF) |

Errors are logged as `file:line: message` for an unknown key, a duplicate key,
or a malformed line. The parser reports **every** error in the file before
returning 1, not only the first.

Path expansion, applied only to `LOCAL`, `FILTER_FROM` and `MOUNT_CACHE_DIR`:
a leading `~/` or `$HOME/` becomes `$HOME/`. Nothing else is expanded.

### Validation

`pair_validate_value <key> <value>` logs the reason and returns 1 when the
value is invalid. `pair_load` and `add` both use it, so the rules live in one
place.

Every value is rejected when it contains a control character, such as a tab
(it would break `--porcelain` output).

| Key | Rule |
|---|---|
| `REMOTE` | `<name>:<path>`. `name` is non-empty, does not start with `-` or a space, and contains no `:` or `/`. `path` may be empty. Whether the remote exists is checked at use time by `rclone.sh` (step 3), not here. |
| `LOCAL` | Absolute after expansion. Not `/`, not `$HOME` itself (D3). No trailing `/` (stripped on load). |
| `SYNC_MODE` | empty, `push`, `pull`, or `bisync` |
| `FILTER_FROM` | absolute after expansion (whether it exists is checked by `check`) |
| `MOUNT_CACHE_MODE` | `off`, `minimal`, `writes`, `full` |
| `MOUNT_CACHE_DIR` | absolute after expansion |
| `MOUNT_CACHE_MAX_SIZE` | `off`, or `^[0-9]+(\.[0-9]+)?[bBkKmMgGtTpP]?$` |
| `MOUNT_CACHE_MAX_AGE` | `^([0-9]+(\.[0-9]+)?(ms|s|m|h|d|w|M|y))+$` |

### Loading

`pair_load <pair> <config_name>` (D1):
1. Parses `rclonex.conf` if it exists. Allowed keys: `FILTER_FROM` and
   `MOUNT_*`.
2. Parses the pair file. All keys are allowed.
3. Merges in this order: built-in defaults, then `rclonex.conf`, then the
   pair file.
4. Validates every value and checks that `REMOTE` and `LOCAL` are present.
   An error names where the value came from: the pair file, `rclonex.conf`,
   or `default` for a built-in default, never a file that didn't set it.
5. Fills the associative array with **every** key, including `PAIR` (the ID)
   and empty `SYNC_MODE`/`FILTER_FROM`, so callers are safe under `set -u`.

It returns 1 when a file is missing or invalid, after all errors are logged.

### Writing

`pair_write <pair> <config_name>` writes a new pair file containing the keys
that have a value:
- It creates `pairs.d` (`mkdir -p`) if needed.
- Each value is written in double quotes, or in single quotes when it
  contains `"`. A value containing both quote characters, or a newline, is an
  error.
- It writes a dotfile temp in `pairs.d`, then `ln` it into place and removes
  the temp. `ln` fails when the target already exists, so the write is atomic
  and never overwrites (return 1 with `Pair already exists`).
- A header comment line names the pair and the creating command.

## `lib/prompt.sh` and `lib/__prompt-basic.sh`

Follow the Prompt Library section of `lib/AGENTS.md` exactly. In this step:

- `prompt.sh` handles the selection rules except auto-whiptail.
  `RCLONEX_PROMPT=whiptail` logs a warning (`whiptail backend not available
  yet`) and uses basic. Step 6 completes the selection.
- Basic backend:
  - `ask_text` uses `read -r -e -i "$default" -p "$prompt: "`. The prompt
    goes to stderr because `read -p` writes there.
  - `ask_confirm` shows `[y/N]` or `[Y/n]` and accepts `y`, `yes`, `n`, `no`
    in any case. An empty answer takes the default. Any other answer asks
    again.
  - `ask_choice` prints a numbered list to stderr and asks again until it
    gets a valid number.
  - EOF (Ctrl-D) means cancel and returns 1.
  - When stdin is not a TTY, every function logs an error and returns 2.

## `cmd/list.sh`

`list [--porcelain]`, no positional arguments.

| Column | Value |
|---|---|
| PAIR | ID |
| REMOTE | `REMOTE` |
| LOCAL | `LOCAL`, with `$HOME/` shown as `~/` in the table only |
| SYNC | `SYNC_MODE` or `-` |

- Step 4 appends the MOUNTED, ENABLED and ACTIVE columns, after these
  existing columns, never between them.
- Table: a header row and widths computed in Bash (no `column` dependency).
  Colors follow stdout (`color_code 1`). The header is bold.
- `--porcelain`: no header, tab-separated, no colors, raw `LOCAL`, the empty
  string for an unset sync mode.
- A pair that fails to load prints its errors and a warning (`[pair]
  invalid, fix it with 'rclonex edit pair'`) and is left out. The command
  still exits 0. (`check` does not exist until step 3.)
- With no pairs, log `No pairs configured (see 'rclonex add')` to stderr,
  print nothing on stdout, and exit 0.

## `cmd/add.sh`

`add <pair> [-r|--remote R] [-l|--local L] [-s|--sync-mode M] [-f|--filter-from F]`

- `--sync-mode` takes `push`, `pull`, `bisync`, or `none`. `none` is the
  explicit "no sync mode": nothing is asked and no `SYNC_MODE` is written.
  An empty value is rejected like a missing one.
- Without a TTY, a missing `--sync-mode` is not an error. The pair is written
  without `SYNC_MODE`.
- `--filter-from` is optional and never asked for. It is validated like the
  `FILTER_FROM` key (`~/` allowed, then absolute). A missing file is a
  warning, as for `LOCAL`.
- `MOUNT_*` keys are not options; set them with `edit` or as defaults in
  `rclonex.conf`.

Validation (exit 2 on failure):
- Exactly one positional argument, which must be a valid ID.
- Values given as options must pass `pair_validate_value`.
- If `REMOTE` or `LOCAL` is missing and stdin is not a TTY: `Missing
  --remote/--local (no terminal to prompt)`.

Errors with exit 1: the pair already exists (checked again by `pair_write`).

Flow:
1. On a TTY, prompt for any missing value: `ask_text` for `REMOTE` and
   `LOCAL`, and `ask_choice` for the sync mode with `none`, `push`, `pull`,
   `bisync`. When `--remote`/`--local` are given on a TTY but
   `--sync-mode` is not, still ask for it (`--sync-mode none` skips it). Re-ask on an invalid answer,
   with an empty field (the error shows what was wrong). A cancel returns 1.
2. Write with `pair_write`, then `log_success "Added pair <pair>"`.
3. Log a warning when `LOCAL` does not exist yet. It is not created here.

## `cmd/edit.sh`

`edit <pair>` (D2):

1. Validation: one argument, and the pair exists (exit 2 otherwise).
2. Pick the editor: `$VISUAL`, then `$EDITOR`, then `nano`, then `vi`, using
   the first one found with `command -v`. The variable may hold arguments
   (`code --wait`), so split it into an array with `read -ra`. This is the
   only place a string is split, and it is documented in a comment.
3. Copy the pair file to a dotfile temp in `pairs.d`, keeping its mode.
   Clean the temp up on every return path.
4. Run the editor on the temp file.
5. If the content did not change, log `No changes` and return 0.
6. Validate the temp file as if it were the pair. Validation therefore takes
   a file path, not only a pair ID: add the private helper
   `pair_load_file <file> <pair> <config_name>` (public, because a command
   calls it), which `pair_load` also uses.
7. Valid: `mv -f` the temp over the pair file, log success, return 0.
8. Invalid: show the errors and
   `ask_confirm "Edit again?" 1`. Yes goes back to step 4. No discards the
   changes with a warning and returns 1. The original file is never left
   broken.
9. Edit requires a TTY. Without one, exit 2 in validation.

Step 4 adds a warning when the pair's service is active.

## Tests (`tests/test_pairs.sh`, `test_prompt.sh`, `test_list.sh`, `test_add.sh`, `test_edit.sh`)

Each item below is a test case run under the step 1 harness.

- Parser fixtures: every line rule above (valid and invalid), a duplicate key,
  an unknown key, an unknown key in `rclonex.conf` (such as `REMOTE`), CRLF, a
  last line without a newline, `~/` and `$HOME/` expansion, `$OTHER/` not
  expanded, a value with spaces.
- Several errors in one file are all reported, each as `file:line`.
- Discovery ignores a symlink, `.hidden.conf`, `x.conf.disabled`,
  `bad id.conf` and a directory named `x.conf`.
- `add` without a TTY and without `--remote`: exit 2, no file written.
- `add` an existing pair: exit 1, file unchanged.
- `add` with `LOCAL=/` or `LOCAL=~`: exit 2.
- `add` short options `-r/-l/-s/-f` match the long ones; `--sync-mode none`
  writes no `SYNC_MODE` and is not asked on a TTY; an empty option value
  is exit 2.
- `add` round trip: `pair_load` reads back exactly what was written,
  including a value containing `"`.
- `list` and `list --porcelain` with 0, 1, several and invalid pairs. Check
  that porcelain has tab separators and no escape sequences, even with
  `FORCE_COLOR=1`.
- `edit` with `EDITOR` set to a script that applies a scripted change: a
  valid change is saved, an invalid change keeps the original, and no temp
  files remain in `pairs.d`.
- Prompt basic backend driven through a pty (`script -qc`): yes/no/default,
  EOF cancel, re-ask on invalid input. With no TTY each function returns 2.
- `grep -nE '(^|[^_])(source|\.)[[:space:]].*\.conf|eval'` finds no sourcing
  or eval of config files.
