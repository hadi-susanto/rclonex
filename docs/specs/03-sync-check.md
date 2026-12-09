# 03 — `feature/sync-check`

Adds rclone detection and remote checks, the read-only `check` doctor (for
rclone and the pair files only), and `sync`.

## Files

| File | Change |
|---|---|
| `lib/rclone.sh` | new |
| `lib/pairs.sh` | add `pair_skipped_files` and `pair_global_valid` for `check` |
| `tests/lib/harness.sh` | add `mock_missing` (below) |
| `cmd/check.sh`, `cmd/sync.sh` | new |
| `cmd/main.sh`, `cmd/help.sh` | route and document `check`, `sync` |
| `CLAUDE.md` | record D7 and D9 and the check output format |

## `lib/rclone.sh`

Guard: `__RCLONEX_RCLONE_LOADED`. Sources `log.sh`. It never parses pair
files: callers pass in values or a loaded config array.

| Function | Behavior |
|---|---|
| `rclone_available` | 0 when `command -v rclone` succeeds |
| `rclone_version <result_name>` | Sets e.g. `1.68.2`, taken from the first line of `rclone version`. Returns 1 when rclone is missing or the output cannot be parsed. |
| `rclone_remote_name <remote>` | Prints the part before the first `:` |
| `rclone_remote_exists <remote>` | 0 when the remote's name is in `rclone listremotes`. The listing is cached in the private global `__rclone_remotes_cache`, so it runs once per process. Returns 2 when listing fails, so the caller can tell "missing" from "cannot ask". |
| `rclone_remote_reachable <remote>` | Runs `rclone lsf --max-depth 1 --dirs-only --contimeout 15s --timeout 30s --retries 1 --low-level-retries 1 <name>:` against the remote's **root**, so a `push` target folder that doesn't exist yet still counts as reachable. Output is discarded. 0 when the command succeeds. |
| `rclone_sync_args <config_name> <dry_run> <resync> <args_name>` | Fills the argument array (see below). Returns 1 when `SYNC_MODE` is empty or unknown. |

Sync arguments, built as an array and never as a string:

| Mode | Arguments |
|---|---|
| `push` | `sync LOCAL REMOTE` |
| `pull` | `sync REMOTE LOCAL` |
| `bisync` | `bisync LOCAL REMOTE` |

The following are appended in a fixed order:
- `--filter-from FILE` when `FILTER_FROM` is set.
- `--dry-run` when requested.
- `--resync` (bisync only) when requested.

Step 4 adds `rclone_mount_args`.

## `lib/pairs.sh` additions

| Function | Behavior |
|---|---|
| `pair_skipped_files <files_name>` | Fills the array with every `*.conf` entry in `pairs.d` (dotfiles included) that `pair_list` ignores: a symlink, a dotfile, an invalid ID, or not a regular file. Sorted. |
| `pair_global_valid` | Parses `rclonex.conf` and validates its values (paths expanded). 0 when the file is absent. Returns 1 after logging every error. |

## Harness addition: `mock_missing <name>...`

A real `rclone` may sit later on `PATH` (it does on the developer machine),
so removing the mock link is not enough to test "rclone missing".
`mock_missing` replaces `PATH` with one sandbox directory of links to every
executable on the original `PATH`, except the mocks and the given names.
Mocks that are not hidden stay first.

## `cmd/check.sh`

`check [<pair>] [--offline]`. It is **read-only**: it calls only
`rclone version`, `rclone listremotes` and `rclone lsf`. It creates nothing
and changes nothing.

Output goes to stdout with one line per check. Colors follow stdout. The
status is padded to six characters and colored (`OK` green, `WARN` yellow,
`FAIL` red, `SKIP`/`INFO` dim). Parser and validation errors from
`lib/pairs.sh` go to stderr as usual, and the `FAIL` line points to them.

```
OK    rclone 1.68.2
FAIL  documents: remote 'onedrive' not found in rclone listremotes
WARN  photos: LOCAL /home/u/Pictures does not exist yet
SKIP  documents: reachability (--offline)
```

Checks in this step:

| Check | Result |
|---|---|
| rclone present and version | OK, or FAIL when missing. All remote checks are then SKIP. A version that cannot be parsed is WARN (`rclone (unknown version)`). |
| `rclonex.conf` parses | OK, or FAIL (the parser errors are shown) |
| Each pair file parses and validates | OK or FAIL. After a FAIL the pair's other checks are skipped silently. |
| Skipped files in `pairs.d` (symlink, dotfile, bad ID, not regular) | WARN for each `*.conf` that is ignored. Other suffixes are silent, because renaming is how you disable a pair. |
| Remote exists | OK, or FAIL. When the listing itself fails: FAIL once for rclone, and SKIP for each pair. |
| Remote reachable | OK, FAIL, or SKIP with `--offline` |
| `LOCAL` | OK when it is a writable directory. WARN when it is missing. FAIL when it exists but is not a directory or is not writable. |
| `FILTER_FROM` | when set: OK if it is a readable file, otherwise FAIL |
| `SYNC_MODE` | INFO line `sync mode: none` when empty (not a failure) |

- With `<pair>`, only that pair is checked, plus the global checks (rclone and
  `rclonex.conf`). The skipped-files warnings are shown only without
  `<pair>`. An invalid or unknown pair exits 2.
- With no pairs, an `INFO  no pairs configured` line is printed.
- A summary line goes to stderr (`3 OK, 1 WARN, 0 FAIL`).
- Exit 1 on any FAIL, otherwise 0.
- Step 4 adds fusermount, the unit, orphan and linger checks.

## `cmd/sync.sh`

`sync <pair>... [--dry-run] [--resync] [-y]`

Validation (exit 2), D7 and D9 confirmed:
- At least one pair, and every pair exists. A pair named twice runs once.
- Each pair loads, and its `SYNC_MODE` is set. A missing mode is reported for
  each pair, all in the same run.
- `--resync` while any target pair is not `bisync` (D9).
- A confirmation is needed (any `push`/`pull` pair, and no `-y` or
  `--dry-run`) but stdin is not a TTY.

Flow:
1. If rclone is missing: `log_error`, return 1.
2. Confirmation, once for all pairs, only when a `push`/`pull` pair is
   present and neither `-y` nor `--dry-run` is given. Print the plan to
   stderr, for example:
   ```
   documents  push  /home/u/Documents  →  onedrive:Documents   (deletes extra files on onedrive:Documents)
   photos     pull  gdrive:Photos      →  /home/u/Pictures     (deletes extra files on /home/u/Pictures)
   notes      bisync /home/u/Notes    ⇄  dropbox:Notes
   ```
   then `ask_confirm "Proceed?" 0`. Declining logs a warning and returns 1.
3. For each pair, continuing past failures (Multiple Targets rule):
   1. Check the remote (D7). `rclone_remote_exists` fails → `[pair] remote
      not found`, and the pair fails. When the listing itself fails →
      `[pair] cannot list rclone remotes`, and the pair fails. `rclone_remote_reachable` fails →
      `[pair] remote unreachable`, and the pair fails.
   2. For `push` and `bisync`, `LOCAL` must exist as a directory, or the pair
      fails. For `pull`, rclone creates it.
   3. `log_info "[pair] <mode> …"`, then run `rclone "${args[@]}"` without
      `exec`. rclone's output passes straight through.
   4. When rclone fails on a `bisync` without `--resync`, add the hint
      `log_info "[pair] the first bisync run needs --resync (check the paths first)"`.
      `--resync` is never added automatically.
4. Return 1 if any pair failed.

## Tests (`tests/test_rclone.sh`, `test_check.sh`, `test_sync.sh`)

Each item below is a test case run under the step 1 harness. Extend `tests/mocks/mock` only through its state files.

Use a mock `rclone` that logs its argv, with `listremotes`, `version` and
`lsf` answers driven by environment variables.

- `sync a` for a push pair, without a TTY and without `-y`: exit 2, and
  rclone is never called.
- `sync a -y` (push): the log shows exactly
  `sync <LOCAL> <REMOTE>`. For pull it is `sync <REMOTE> <LOCAL>`, and for
  bisync `bisync <LOCAL> <REMOTE>`.
- `--dry-run` needs no confirmation and appends `--dry-run`.
- `--resync` on a bisync pair is passed once. On a push pair it exits 2.
- A missing remote or an `lsf` failure fails that pair, the other pairs
  still run, and the exit is 1.
- A pair with no `SYNC_MODE`: exit 2 with the pair named.
- `FILTER_FROM` with spaces in the path reaches rclone as a single argument.
- Confirmation through a pty: "n" logs a warning, rclone is not called, and
  the exit is 1.
- `check` (all OK) exits 0. Missing rclone (`mock_missing rclone`) gives
  FAIL and exit 1. Remote
  missing gives FAIL. `--offline` makes no `lsf` call. A bad pair file gives
  FAIL with `file:line`. A symlinked `x.conf` gives WARN. Nothing is created
  in `HOME` (compare `find` before and after).
- `listremotes` runs only once per process (count the calls in the mock log).
