# 09a — `feature/rclone-passthrough`

Lets `sync` and `mount` pass extra rclone arguments for one run. Everything
after `--` goes to rclone unchanged (D53):

```sh
rclonex sync docs -- -v                       # show what rclone did
rclonex sync docs -- --force                  # bisync past its max-delete check
rclonex sync a b --dry-run -- --bwlimit 2M    # every listed pair gets the args
rclonex mount photos -- --vfs-cache-mode=full
```

rclone prints nothing on a successful run without `-v`, and `bisync` stops
when too many files were deleted unless it gets `--force`. Both are one-off
choices, so they belong on the command line rather than in the pair file.
Spec 09b adds `RCLONE_ARG` for flags a pair should get on every run.

Unknown options before `--` stay errors. rclonex does not pass unknown
options through implicitly: without rclone's flag table it cannot tell a
flag's value (`--bwlimit 2M`) from a pair name, a typo would reach rclone,
and any option rclonex adds later would change the meaning of existing
commands.

## Files

| File | Change |
|---|---|
| `lib/rclone.sh` | `rclone_sync_args` and `rclone_mount_args` append an optional extra args array; `rclone_command_line` formats a command for logs (D56) |
| `cmd/sync.sh` | `__parse_args` collects the args after `--` (D53); they reach every pair's command (D54); the plan and the run log show the full rclone command (D56); the bisync arrow becomes `↔` |
| `cmd/mount.sh` | `__parse_args` collects the args after `--` (D53); `--daemon` among them exits 2 (D55); logs the full rclone command, background and foreground (D56) |
| `cmd/help.sh` | `sync` and `mount` help: usage line, the `--` section, examples |
| `docs/advanced-features.md` | new: passing rclone flags with `--` (spec 09b adds `RCLONE_ARG` to it) |
| `README.md`, `CLAUDE.md` | `sync` and `mount` rows, link to the advanced doc |
| `tests/test_rclone.sh`, `test_sync.sh`, `test_mount.sh` | below |

No change to `service`: the unit holds no flags, and its
`mount --foreground <pair>` gets none from the command line. A service
gets extra flags only from `RCLONE_ARG` (09b).

## Parsing (D53)

- `sync <pair>... [--dry-run] [--resync] [-y] [-- <rclone args>...]`
- `mount <pair> [--foreground] [-- <rclone args>...]`
- Every argument after the first `--` is an rclone argument, kept as is and
  in order, including a later `--`. Pairs must come before `--`.
- This replaces the current meaning of `--` (end of options, pairs follow).
  Pair IDs cannot start with `-`, so that meaning was never needed.
  `sync -- docs` now exits 2 with "Specify at least one pair".
- `--` with nothing after it passes nothing.
- The args go into a third parsed array, `extra_args`, next to `options`
  and `args` (`__parse_args options args extra_args "$@"`).

## Placement and checks (D54, D55)

The args come after every argument rclonex builds and before `--daemon`:

```text
rclone sync LOCAL REMOTE [--filter-from F] [--dry-run] [--resync] ARGS...
rclone mount REMOTE LOCAL --vfs-cache-mode ... [--filter-from F] ARGS... [--daemon]
```

09b puts `RCLONE_ARG` before them, so the command line beats the pair file.
rclone uses the last value of a flag that takes one value, so
`-- --vfs-cache-mode=full` overrides `MOUNT_CACHE_MODE` for that run.

- `sync` with several pairs passes the same args to each one. With mixed
  modes, a flag that one command does not accept (for example `--force`,
  which only `bisync` has) fails that pair, and rclone reports why. The
  other pairs still run, as for any failing pair.
- rclonex does not check the args (D54). Space-separated values
  (`--bwlimit 2M`) work because nothing is split or reordered.
- The args do not change whether `sync` asks for confirmation: that still
  depends on the modes, `-y`, and rclonex's own `--dry-run`. Passing
  `-- --dry-run` still asks, and the docs say to use rclonex's `--dry-run`
  instead.
- `mount` refuses `--daemon` and `--daemon=<value>` among the args with exit
  2 (D55): `--daemon is set by rclonex: run mount without --foreground for a
  background mount`. rclonex already chooses background or foreground, and
  `--daemon` with `--foreground` would break the `Type=notify` service.
  Other `--daemon-*` flags (`--daemon-timeout`, `--daemon-wait`) pass. The
  check runs in `__validate_options`, before anything is mounted.
- `sync` refuses nothing. `--dry-run` and `--resync` after `--` reach rclone
  as given. rclonex's `--resync` check (bisync pairs only) covers only its
  own option.

## `lib/rclone.sh` (D56)

| Function | Change |
|---|---|
| `rclone_sync_args <config_name> <dry_run> <resync> <args_name> [extra_name]` | Appends the `extra_name` array last. |
| `rclone_mount_args <config_name> <args_name> [extra_name]` | Same; the caller still adds `--daemon` after it. |
| `rclone_command_line <args_name> <result_name>` (new) | Sets the result to `rclone` followed by each argument quoted with `printf %q`, so a logged command can be copied into a shell. |

09b reuses `extra_name`: the caller passes the pair's `RCLONE_ARG` values
followed by the command-line args, so the library stays unaware of where
they came from.

## Commands

### `sync` (D56)

- The run log keeps its direction line `[pair] <mode> A → B` and adds the
  full command on a second line, like `mount` (`%q`-quoted, including
  `--dry-run` and the passed args):

  ```text
  [INFO] [docs] bisync /data/docs ↔ od:docs
  [INFO] [docs] rclone bisync /data/docs od:docs -v
  ```

- The confirmation plan keeps its aligned summary line per pair and adds the
  full command on the next line, indented, so passed flags are visible
  before the user confirms.
- The `bisync` arrow, in the plan and the run log, changes from `⇄`
  (U+21C4) to `↔` (U+2194). Many terminal fonts lack `⇄`, and the fallback
  glyph is drawn wider than its one cell, so it covers the space before the
  destination. `↔` comes from the same block as `→` and renders like it.

### `mount` (D56)

- Logs `[pair] rclone mount ... --daemon` before a background mount, and the
  full command before `exec` in `--foreground`, so a service's journal shows
  it too. The existing `mounting REMOTE at LOCAL` messages stay.

### `help`

- `sync` usage: `rclonex sync <pair>... [--dry-run] [--resync] [-y] [-- <rclone args>...]`;
  `mount` usage: `rclonex mount <pair> [--foreground] [-- <rclone args>...]`.
- A short section: arguments after `--` go to rclone unchanged, after
  rclonex's own; the full command is logged; see `docs/advanced-features.md`.
  `mount` adds that `--daemon` is refused. `sync` adds that the args go to
  every listed pair.
- Examples: `rclonex sync docs -- -v`, `rclonex sync docs -- --force`,
  `rclonex mount photos -- --vfs-cache-mode=full`.

## `docs/advanced-features.md`

A new user doc, linked from the README's command section:

- passing rclone flags with `--`: format, examples (`-v`, `-P`,
  `--bwlimit 2M`, bisync `--force`), which rclone command receives them for
  each pair kind;
- order: they come last, so they override rclonex's own flags for that run;
  use rclonex's `--dry-run` and `--resync`, not rclone's; `mount` refuses
  `--daemon`;
- several pairs in one `sync` all get the args;
- the full command is logged, so never pass passwords, keys, or tokens this
  way: they would show in the terminal and in `ps` while rclone runs. Store
  credentials with `rclone config`.

## Tests

- `test_rclone.sh`:
  - the extra args come last in `rclone_sync_args` (after `--dry-run` and
    `--resync`) and in `rclone_mount_args`;
  - without `extra_name` the arguments are unchanged;
  - `rclone_command_line` quotes an argument with a space and leaves plain
    ones bare.
- `test_sync.sh`:
  - `sync a -- -v --bwlimit 2M` passes them in order after `--dry-run`, with
    `2M` kept as its own argument;
  - `sync a b -- -v` passes them to both pairs;
  - `sync -- a` exits 2 ("Specify at least one pair");
  - an unknown option before `--` still exits 2;
  - `--` with nothing after it changes nothing;
  - the plan shows the full command under each pair, and `↔` for a bisync
    pair (the old `⇄` assertion updated);
  - the run log shows the direction line, with `↔` for bisync, then the
    full command.
- `test_mount.sh`:
  - the args come before `--daemon`;
  - `--foreground` execs with them;
  - `-- --daemon` and `-- --daemon=true` exit 2 and run no `rclone mount`;
  - `-- --daemon-timeout=5s` passes;
  - the command is logged in both modes.
