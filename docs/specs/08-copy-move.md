# 08 — `feature/copy-move`

Adds four `SYNC_MODE` values that run `rclone copy` and `rclone move`
through the existing `sync` command (D48):

| Mode | rclone | Deletes |
|---|---|---|
| `copy-push` | `copy LOCAL REMOTE` | nothing |
| `copy-pull` | `copy REMOTE LOCAL` | nothing |
| `move-push` | `move LOCAL REMOTE` | each moved file from LOCAL |
| `move-pull` | `move REMOTE LOCAL` | each moved file from REMOTE |

`copy` and `move` work in both directions, so the direction is part of the
value. `push`, `pull`, and `bisync` keep their names: renaming them to
`sync-push`/`sync-pull` would break existing pair files and leave `bisync`
as the odd one out.

These are plain copies and moves (D49). rclonex adds only the flags `sync`
already adds (`--filter-from`, `--dry-run`). `move` keeps the source's
directories, now empty, because `--delete-empty-src-dirs` is not passed.
A later spec adds a way to pass extra rclone flags.

A pair with any of these modes is a sync pair (D13): `mount` and
`service enable` refuse it, and `sync` refuses a LOCAL that is a mount
point. `LOCAL` may still not be `/` or `$HOME` for every mode (D50), so the
rules stay the same for every sync pair.

## Files

| File | Change |
|---|---|
| `lib/pairs.sh` | `PAIR_SYNC_MODES`, `pair_sync_mode_info`; `SYNC_MODE` validation uses them (D52) |
| `lib/rclone.sh` | `rclone_sync_args` builds `copy` and `move` arguments |
| `cmd/sync.sh` | confirmation, plan, LOCAL check, and messages read the mode table (D51, D52) |
| `cmd/add.sh`, `cmd/edit/interactive.sh` | the sync mode prompts offer the new values; `add --sync-mode` and `edit --set SYNC_MODE=` accept them through validation |
| `cmd/help.sh` | `sync` and `add` help list the new modes |
| `README.md`, `CLAUDE.md` | document the modes and D48–D52 |
| `tests/test_pairs.sh`, `test_rclone.sh`, `test_sync.sh`, `test_add.sh`, `test_edit.sh` | below |

No change to `list` (its table sizes columns to fit), `check` (it reports
any `SYNC_MODE` as a sync pair), the rest of `edit` (D15 already covers any
value), `add`'s mount flags (D40 already refuses them with any sync mode), or
`mount`/`service` (they refuse any `SYNC_MODE`).

## `lib/pairs.sh` (D52)

One table describes every mode, so `sync` stops comparing mode names in
several places:

```bash
# Every SYNC_MODE value, in the order help and prompts list them.
declare -gra PAIR_SYNC_MODES=(push pull bisync copy-push copy-pull move-push move-pull)
```

`pair_sync_mode_info <mode> <result_name>` fills an associative array and
returns 1 for an empty or unknown mode:

| Mode | `DIRECTION` | `DELETES` |
|---|---|---|
| `push` | `push` | `dest` |
| `pull` | `pull` | `dest` |
| `bisync` | `both` | `none` |
| `copy-push` | `push` | `none` |
| `copy-pull` | `pull` | `none` |
| `move-push` | `push` | `source` |
| `move-pull` | `pull` | `source` |

- `DIRECTION`: `push` copies LOCAL → REMOTE, `pull` copies REMOTE → LOCAL,
  `both` is bisync.
- `DELETES`: what rclone may delete outside of plain overwrites. `dest` =
  extra files on the destination, `source` = moved files on the source.
  `bisync` is `none` here because it only copies deletions the user already
  made, and it did not need a confirmation before this change either.

`SYNC_MODE` validation accepts an empty value or a member of
`PAIR_SYNC_MODES`. The reason becomes
`must be one of: push, pull, bisync, copy-push, copy-pull, move-push, move-pull`,
built from the array.

The `LOCAL` reasons (`a pull would replace ...`) stay as they are (D50).

## `lib/rclone.sh`

`lib/rclone.sh` may not source `pairs.sh`, so `rclone_sync_args` keeps
its own `case` on `SYNC_MODE` and gains four branches:

| Mode | Arguments |
|---|---|
| `copy-push` | `copy LOCAL REMOTE` |
| `copy-pull` | `copy REMOTE LOCAL` |
| `move-push` | `move LOCAL REMOTE` |
| `move-pull` | `move REMOTE LOCAL` |

`--filter-from` and `--dry-run` are appended in the same order as before.
`--resync` stays bisync-only. Its doc comment lists all seven modes. The
`rclone_remote_reachable` comment says "a push-direction target" instead of
"a push target".

## `cmd/sync.sh`

Every mode-dependent decision reads `pair_sync_mode_info`:

| Decision | Before | After |
|---|---|---|
| Needs confirmation (`__has_destructive_pair`) | mode is `push` or `pull` | `DELETES` is not `none` (D51) |
| LOCAL must already be a directory | mode is not `pull` | `DIRECTION` is not `pull` (rclone creates a missing destination) |
| Plan side order | `pull` → REMOTE first | `DIRECTION` is `pull` → REMOTE first |
| Arrow (plan and the `[pair] mode A → B` log line) | `⇄` for `bisync` | `⇄` for `DIRECTION` `both` |
| Failed-run `--resync` hint | `bisync` only | unchanged |
| `--resync` on a non-bisync pair | exit 2 (D9) | unchanged; copy and move pairs are listed too |

Plan notes, by `DELETES`:

| `DELETES` | Note |
|---|---|
| `dest` | `(deletes extra files on <to>)` (unchanged) |
| `source` | `(deletes moved files from <from>)` |
| `none` | none |

The plan's mode column is as wide as the longest mode in the plan (it was a
fixed `%-6s`, too narrow for `copy-push`), like the pair and source columns.

The `SYNC_MODE is not set` error lists the modes from `PAIR_SYNC_MODES`
instead of the hard-coded `push, pull, or bisync`.

## `cmd/add.sh` and `cmd/edit/interactive.sh`

`add -s/--sync-mode` and `edit --set SYNC_MODE=...` accept `none` or any
member of `PAIR_SYNC_MODES`; anything else is rejected by the existing
validation (exit 2). Both sync mode prompts become
`ask_choice ... none "${PAIR_SYNC_MODES[@]}"`, so the new values come after
the existing ones and the old choice numbers stay the same.

## Help, README, CLAUDE.md

`sync` help:

```text
Syncs each sync pair in its SYNC_MODE:
  push       rclone sync LOCAL REMOTE     (deletes extra files on REMOTE)
  pull       rclone sync REMOTE LOCAL     (deletes extra files on LOCAL)
  bisync     rclone bisync LOCAL REMOTE
  copy-push  rclone copy LOCAL REMOTE
  copy-pull  rclone copy REMOTE LOCAL
  move-push  rclone move LOCAL REMOTE     (deletes moved files from LOCAL)
  move-pull  rclone move REMOTE LOCAL     (deletes moved files from REMOTE)

copy and move never delete extra files on the destination, but like sync
they overwrite destination files that differ. move keeps the source's
directories, now empty.
...
push, pull, move-push, and move-pull show the plan and ask for confirmation
unless -y or --dry-run is given.
```

`add` help lists the values for `-s`. The README's `SYNC_MODE` row, the
`sync` table, and the warnings section gain the new modes, and `CLAUDE.md`'s
`sync`/`add` rows, `SYNC_MODE` row, and Layout comment are updated to match.

## Tests

- `test_pairs.sh`: every member of `PAIR_SYNC_MODES` validates; `copy`,
  `move`, and `copy-both` are rejected with the new reason;
  `pair_sync_mode_info` matches the table above for all seven modes and
  returns 1 for an empty or unknown mode.
- `test_rclone.sh`: `test_sync_args_per_mode` covers the four new modes;
  `--filter-from`/`--dry-run` order is unchanged for `move-pull`; `--resync`
  is never added to a copy or move pair.
- `test_sync.sh`:
  - each new mode runs the right `rclone copy`/`rclone move` command;
  - `copy-push` and `copy-pull` run without a terminal and without `-y`;
  - `move-push` and `move-pull` without a terminal or `-y` exit 2, and
    `--dry-run` needs no confirmation;
  - `--resync` on a copy or move pair exits 2;
  - `copy-push`/`move-push` need an existing LOCAL, `copy-pull`/`move-pull`
    do not;
  - the confirmation plan of a `push` + `move-pull` + `copy-push` run shows
    `REMOTE → LOCAL` for `move-pull`, the `deletes moved files from` note,
    no note for `copy-push`, and aligned columns.
- `test_add.sh`: `-s copy-push` is written; `-s copy` exits 2 and writes
  nothing; the prompt offers the new modes.
- `test_edit.sh`: `--set SYNC_MODE=move-pull` is saved, `--set SYNC_MODE=copy`
  exits 2; the interactive prompt offers the new modes.
- `test_readme.sh` runs any new `rclonex ...` README example as before.
