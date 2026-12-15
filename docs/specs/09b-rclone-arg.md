# 09b — `feature/rclone-arg`

Adds `RCLONE_ARG`, an advanced pair key that passes extra rclone flags on
every run, one argument per line (D57):

```ini
# ~/.config/rclonex/pairs.d/inbox.conf
REMOTE="onedrive:Inbox"
LOCAL="~/Inbox"
SYNC_MODE="move-push"
RCLONE_ARG=--delete-empty-src-dirs
RCLONE_ARG=--bwlimit=2M
RCLONE_ARG="--backup-dir=onedrive:Old Inbox"
```

Each line becomes exactly one argument, so nothing is ever split, globbed,
or evaluated, and spaces need no escaping. It replaces the `CLAUDE.md` rule
"no free-form extra-flags key in v1", which was about splitting one string.

It builds on 09a, which passes the arguments after `--` to rclone for one
run, extends `rclone_sync_args` and `rclone_mount_args` with an extra args
array, and logs the full rclone command (D56). `RCLONE_ARG` is the
persistent form, and the only one a service gets.

`RCLONE_ARG` is for users who know rclone. rclonex checks only the format
(D58). Duplicates, conflicts with flags rclonex sets, and flags that the
pair's rclone command does not accept are the user's responsibility, and
rclone reports them itself. `add` and `edit` never write it (D60).

## Files

| File | Change |
|---|---|
| `lib/pairs.sh` | parser collects `RCLONE_ARG` lines; `pair_load`, `pair_load_file`, `pair_read_values` take an optional args array (D61); value checks (D58); `rclonex.conf` refuses the key (D59) |
| `cmd/sync.sh` | passes the pair's args, then the command-line args, as the extra array (09a) |
| `cmd/mount.sh` | same |
| `cmd/edit.sh`, `cmd/edit/interactive.sh` | `--set`/`--unset RCLONE_ARG` exit 2 with the hand-edit hint; `RCLONE_ARG` lines survive every edit (D60); the args are shown read-only, and a pair-kind change warns (D65) |
| `cmd/add.sh` | prints the hand-edit hint after adding a pair (D60) |
| `cmd/check.sh` | INFO line with the argument count (D62) |
| `cmd/list.sh` | `ARGS` column with the argument count; `--porcelain` adds it as the 8th field (D64) |
| `cmd/help.sh` | `add`, `edit`, `sync`, and `mount` help mention `RCLONE_ARG` |
| `docs/advanced-features.md` | new `RCLONE_ARG` section (D63); the "Services" bullet says services get `RCLONE_ARG` |
| `README.md`, `CLAUDE.md` | key table, `list` columns, drop the "no extra-flags key" rule |
| `tests/test_pairs.sh`, `test_sync.sh`, `test_mount.sh`, `test_edit.sh`, `test_add.sh`, `test_check.sh`, `test_list.sh` | below |

No change to `lib/rclone.sh` (09a added the extra args array and
`rclone_command_line`), `remove`, or `service` (the unit holds no flags; the
service's `mount --foreground` reads the pair file and logs the full
command, so `journalctl --user -u rclonex-<pair>` shows it next to any
error rclone reports).

## Format (D57, D58)

- The key is `RCLONE_ARG`. It is the only key that may appear more than
  once; a second `REMOTE` and so on is still a `duplicate key` error.
- Quoting follows the existing rules (`KEY=value`, `KEY="value"`,
  `KEY='value'`), so `RCLONE_ARG="--backup-dir=od:Old Inbox"` is one
  argument with a space.
- The values keep the order of the lines.
- A value must not be empty and must start with `-`. Otherwise the pair is
  invalid, reported as `file:line: RCLONE_ARG must be a flag starting with -,
  such as --bwlimit=2M (write a flag and its value on one line)`. Extra
  rclone arguments are flags, so this costs nothing, and it catches the
  common mistake of a flag and its value on two lines with a clear
  `file:line` error instead of a confusing one from rclone (which rejects
  the stray value as an extra path argument).
- A flag and its value go on one line as `--flag=value`. Two lines
  (`--bwlimit`, then `2M`) are refused by the rule above.
- Values are literal: no `~/` or `$HOME/` expansion, unlike path keys.
- The control-character check applies, as for every value.
- No other check: rclonex does not know rclone's flags. Unlike the command
  line (D55), `--daemon` is not refused; the docs warn against it.

## Placement and precedence

The pair's args come after every argument rclonex builds, then the
command-line args from 09a, then `--daemon`:

```text
rclone sync LOCAL REMOTE [--filter-from F] [--dry-run] [--resync] RCLONE_ARG... CLI_ARGS...
rclone mount REMOTE LOCAL --vfs-cache-mode ... [--filter-from F] RCLONE_ARG... CLI_ARGS... [--daemon]
```

rclone uses the last value of a flag that takes one value, so
`RCLONE_ARG=--vfs-cache-mode=full` overrides `MOUNT_CACHE_MODE`, and a flag
after `--` overrides `RCLONE_ARG` for that run. This is documented, not
prevented (D58). A sync pair passes the args to its `sync`, `bisync`,
`copy`, or `move` command. A mount pair passes them to `mount`, including
the service's `mount --foreground`.

## `lib/pairs.sh` (D59, D61)

`RCLONE_ARG` is not in `PAIR_KEYS`, so loops over the scalar keys (defaults,
prompts, `pair_write`, `pair_file_keys`) never see it. A new constant
`PAIR_ARG_KEY=RCLONE_ARG` names it.

| Function | Change |
|---|---|
| `__pair_parse_file <file> <values_name> <allowed_name> [args_name]` | With `args_name`, `RCLONE_ARG` lines are appended to that indexed array (after the format checks) and may repeat. Without it, an `RCLONE_ARG` line is an error: `file:line: RCLONE_ARG is only allowed in pair files` (D59). |
| `pair_load <pair> <config_name> [args_name]` | Optional third nameref, filled with the pair's args in file order (empty when there are none). The args are parsed and checked whether or not it is given, so an invalid `RCLONE_ARG` makes the pair invalid for every command. |
| `pair_load_file <file> <pair> <config_name> [args_name]` | Same. |
| `pair_read_values <file> <values_name> <keys_name> [args_name]` | Same optional array; `edit` passes it for a pair, not for `--global`. |
| `pair_file_keys` | Parses with a throwaway args array, so a pair file with `RCLONE_ARG` still lists its keys. |
| `pair_apply_changes` | No change: it copies every line whose key is not being changed, so `RCLONE_ARG` lines keep their text and order. A test pins this. |

The optional array keeps the 17 existing `pair_load` calls unchanged; only
`sync`, `mount`, `check`, and `list` pass it. Inside the functions the nameref uses
the file's prefix convention (`load_args_ref`, `parse_args_ref`) so it never
shadows a caller's array.

## Commands

### `sync` and `mount`

- Each pair's args come from `pair_load`. The command builds one extra array,
  the pair's args followed by the command-line args, and passes it to
  `rclone_sync_args` or `rclone_mount_args`.
- The logged command and the `sync` plan (09a, D56) show the args with no
  further change.

### `add` and `edit` (D60)

- Neither offers `RCLONE_ARG`, and `add` never writes it.
- After `add` succeeds and after `edit` saves a pair, an INFO line points to
  the file:
  `Advanced: extra rclone flags go in <file> as RCLONE_ARG lines, edited by hand (see docs/advanced-features.md)`.
  `edit --global` does not print it.
- `edit <pair> --set RCLONE_ARG=...` and `--unset RCLONE_ARG` exit 2 with
  `RCLONE_ARG is edited by hand in <file> (one flag per line)`, before any
  other change is applied.
- Interactive `edit` and `--set`/`--unset` of other keys keep every
  `RCLONE_ARG` line unchanged, and the copy is validated with the args as
  usual.

### `edit`: showing the args and changing the pair kind (D65)

- Interactive `edit` of a pair with args prints them read-only before the
  first prompt, one per line, `%q`-quoted like the logged command:

  ```text
  [INFO] [inbox] extra rclone flags (RCLONE_ARG, edited by hand in ~/.config/rclonex/pairs.d/inbox.conf):
           --delete-empty-src-dirs
           --bwlimit=2M
           --backup-dir=onedrive:Old\ Inbox
  ```

- When an edit (interactive or `--set`/`--unset`) adds or removes
  `SYNC_MODE` on a pair with args, it saves and warns:
  `[pair] has N RCLONE_ARG line(s); check they fit the new <sync|mount>
  command`. It does not refuse: a flag the new command does not accept
  fails at the next run, and rclone reports it (for a service, in the
  journal).

### `list` (D64)

- A new last column, `ARGS`, shows the number of `RCLONE_ARG` lines, or `-`
  when there are none:

  ```text
  PAIR    REMOTE             LOCAL      SYNC       MOUNTED  ENABLED  ACTIVE  ARGS
  inbox   onedrive:Inbox     ~/Inbox    move-push  no       -        -       3
  notes   onedrive:Notes     ~/Notes    bisync     no       -        -       -
  photos  onedrive:Pictures  ~/Photos   -          yes      enabled  active  1
  ```

- `--porcelain` appends the count (`0` when there are none) as the 8th
  field, so scripts that read the first seven fields keep working.
- The flags themselves are not shown; `edit <pair>` and `check` do that.

### `check` (D62)

- For a pair with args, `INFO <pair>: N extra rclone argument(s) (RCLONE_ARG)`.
- An invalid `RCLONE_ARG` already fails the pair through `pair_load`, and an
  `RCLONE_ARG` in `rclonex.conf` fails the global file with the D59 message.
- No other check on the args.

## `docs/advanced-features.md` (D63)

09a creates the doc. This branch adds an `RCLONE_ARG` section:

- what `RCLONE_ARG` is for and how it differs from `--` (every run, and the
  only way to give a service extra flags; the "Services" bullet of the `--`
  section is updated to say so), the format, and examples
  (`--delete-empty-src-dirs` for move pairs, `--bwlimit`, `--fast-list`,
  `--backup-dir=...`);
- one flag per line as `--flag=value`, values literal (no `~`);
- order and precedence: the args come after rclonex's own flags and before
  the command-line args, so they override rclonex's flags (for example
  `MOUNT_CACHE_MODE`) and a flag after `--` overrides them for one run;
  do not add `--dry-run` or `--resync` this way;
- what happens when the same flag is in `RCLONE_ARG` and after `--`: both
  are passed, and rclone decides by the kind of flag:

  | Flag kind | Example | Result |
  |---|---|---|
  | One value | file `--bwlimit=2M`, `-- --bwlimit=10M` | the last wins: the command line for that run |
  | Repeatable | file `--exclude=*.tmp`, `-- --exclude=*.bak` | both apply |
  | Boolean | file `--fast-list` | `-- --fast-list=false` turns it off for one run |
  | Counter | file `-v`, `-- -v` | they add up to `-vv` (debug) |

- never add `--daemon` to a mount pair: the service's `mount --foreground`
  execs rclone, rclone forks and its main process exits, so the
  `Type=notify` unit fails and restarts;
- don't make a one-off override such as bisync's `--force` permanent: pass
  it with `--` when needed, or every run skips bisync's max-delete check;
- which rclone command receives them for each pair kind, and that rclone
  reports flags it does not accept; after changing a pair's kind, check
  that its `RCLONE_ARG` lines fit the new command;
- a highlighted warning: never put passwords, keys, or tokens in
  `RCLONE_ARG` (for example `--s3-secret-access-key`, `--webdav-pass`, or an
  inline `:backend,pass=...:` remote). The full command is logged to the
  terminal and, for services, to the journal, and is visible in `ps` while
  rclone runs. Store credentials with `rclone config`, which keeps them out
  of the command line;
- steps after editing a mount pair with a service: `rclonex check <pair>`,
  then `rclonex service restart <pair>`; for a sync pair, try
  `rclonex sync <pair> --dry-run` first.

## Tests

- `test_pairs.sh`:
  - several `RCLONE_ARG` lines load in file order, with quoted values and
    spaces kept as one argument each, and no `~` expansion;
  - a second `REMOTE` is still a duplicate;
  - an empty value and a value without a leading `-` make the pair invalid
    with `file:line`;
  - `RCLONE_ARG` in `rclonex.conf` fails with "only allowed in pair files";
  - `pair_load` without the third argument still validates the args;
  - `pair_apply_changes` keeps `RCLONE_ARG` lines and their order;
  - `pair_file_keys` works on a file with `RCLONE_ARG`.
- `test_sync.sh`: the pair's args reach `rclone` after `--dry-run`; with
  `-- -v` they come before `-v`; the plan and the run log show them.
- `test_mount.sh`: the pair's args come before the command-line args and
  `--daemon`; `--foreground` execs with them; `RCLONE_ARG=--daemon` is not
  refused (pins D58).
- `test_edit.sh`: `--set RCLONE_ARG=...` and `--unset RCLONE_ARG` exit 2
  and change nothing; interactive edit and `--set` of another key keep the
  `RCLONE_ARG` lines; an invalid `RCLONE_ARG` already in the file makes
  `edit` report the pair invalid; the hint is printed after saving;
  interactive edit lists the args before the prompts; `--set SYNC_MODE=...`
  and `--unset SYNC_MODE` on a pair with args save and print the warning,
  and a pair without args gets no warning.
- `test_list.sh`: the `ARGS` column shows the count or `-`; `--porcelain`
  has 8 fields with `0` for a pair without args.
- `test_add.sh`: the hint with the file path is printed.
- `test_check.sh`: the INFO line; `RCLONE_ARG` in `rclonex.conf` is a FAIL.
