# Commands

Every command accepts `-h`/`--help`, and `rclonex help <command>` shows the
same text. Exit codes: `0` success, `1` failure or a declined confirmation,
`2` usage error, unknown pair, or a confirmation needed without a terminal,
and `130`/`143` when `sync` is interrupted.
`-y`/`--yes` skips confirmations.

| Command | Does |
|---|---|
| [`list`](#list) | Shows every pair with its mount and service state |
| [`add`](#add) | Creates a pair file |
| [`edit`](#edit) | Changes a pair file or `rclonex.conf` |
| [`remove`](#remove) | Deletes a pair file |
| [`sync`](#sync) | Runs a sync pair: push, pull, bisync, copy, or move |
| [`mount`, `unmount`](#mount-and-unmount) | Mounts a mount pair once, or unmounts it |
| [`service`](#service) | Runs a mount pair permanently as a systemd user service |
| [`schedule`](#schedule) | Syncs a sync pair on a timer |
| [`check`](#check) | Read-only health check |
| [`log`](#log) | Shows what a pair's service or schedule logged |

Pair files and their keys are described in
[Configuration](configuration.md).

## list

```bash
rclonex list
rclonex list --porcelain | cut -f1
```

Shows each pair's remote, local directory, sync mode, whether LOCAL is
mounted (`yes`, `no`, or `stale`, see [stale mounts](#stale-mounts)), its
service state (for a sync pair, its schedule's timer), how many
`RCLONE_ARG` lines it has (`ARGS`), and its `SCHEDULE`.
`--porcelain` prints tab-separated rows with no header or colors: pair,
remote, local, sync mode, mounted, enabled, active, args count, schedule.
New columns are only ever appended.

## add

```bash
rclonex add documents
rclonex add documents -r onedrive:Documents -l ~/Documents -s bisync
rclonex add photos --remote onedrive:Pictures --local ~/Photos --sync-mode none
rclonex add photos -r onedrive:Pictures -l ~/Photos --vol-name Photos --cache-mode full
rclonex add backup -r onedrive:Backup -l ~/Documents -s copy-push --schedule 1d
```

Creates `pairs.d/<pair>.conf`. On a terminal it asks for anything missing;
without one, `--remote` and `--local` are required. Options: `-r/--remote`,
`-l/--local`, `-s/--sync-mode` (`push`, `pull`, `bisync`, `copy-push`,
`copy-pull`, `move-push`, `move-pull`, or `none` for a mount pair), and
`-f/--filter-from`. It never overwrites an existing pair.

Mount pairs also take `--vol-name`, `--cache-mode`, `--cache-dir`,
`--cache-max-size`, and `--cache-max-age` (the `MOUNT_*` keys). They are
refused together with any sync mode, and without `-s` they make a
mount pair. On a terminal, a mount pair added without them gets the question
"Customize mount settings?"; an empty answer leaves that key out of the file,
so it keeps following `rclonex.conf`.

Sync pairs also take `--schedule`, `--on-ac-power`, and `--random-delay`
(the `SCHEDULE*` keys); on a terminal, a sync pair added without them gets
"Run it on a schedule?". `add` only saves the keys: enable the schedule with
`rclonex schedule enable <pair>` (see [Schedules](schedule.md)).

## edit

```bash
rclonex edit photos --set MOUNT_VOL_NAME=Photos --unset MOUNT_CACHE_MODE
rclonex edit --global --set MOUNT_CACHE_MAX_SIZE=5G
```

`rclonex edit <pair>` on its own asks for every key with its current value
already typed in: Enter keeps it, editing changes it, and clearing the line
unsets it, so it falls back to `rclonex.conf` or the built-in default. Mount
settings are asked only for mount pairs, and choosing a sync mode removes
them; schedule settings are asked only for sync pairs. It lists the changes
and asks before saving.

- `--set KEY=VALUE` and `--unset KEY` change keys without prompting, for
  scripts (no terminal needed). `--set KEY=` with an empty value also unsets.
- `-g`/`--global` edits `rclonex.conf` the same two ways. A missing file is
  first created from a template that lists every key, commented out with its
  default, so it changes nothing until you set a value.

The file is replaced only when the result is valid, and comments and the
order of the other lines are kept. `edit` refuses to add `SYNC_MODE` to a
pair that has a service, and to remove `SYNC_MODE` or `SCHEDULE` from a pair
that has a schedule. A running service keeps the old settings until
`rclonex service restart <pair>`; `edit --global` lists every pair whose
service is running. A changed `SCHEDULE*` key needs `rclonex schedule
restart <pair>`, and a new sync mode that deletes files gets a warning,
since the schedule runs it without asking.

There is no editor mode: to change comments or edit freely, open the file
(`pairs.d/<pair>.conf` or `rclonex.conf`) in any editor, then run
`rclonex check <pair>`. `check` reports a broken file, and a sync pair that
still has a service.

## remove

```bash
rclonex remove photos -y
```

Deletes the pair file after a confirmation (skipped with `-y`). Files in
LOCAL and on the remote are not touched. It refuses while the pair has a
service or a schedule, or LOCAL is mounted.

## sync

```bash
rclonex sync documents --dry-run
rclonex sync documents notes -y
rclonex sync notes --resync
rclonex sync documents -- -v
```

| Mode | Runs | Deletes |
|---|---|---|
| `push` | `rclone sync LOCAL REMOTE` | extra files on REMOTE |
| `pull` | `rclone sync REMOTE LOCAL` | extra files in LOCAL |
| `bisync` | `rclone bisync LOCAL REMOTE` | deletions are copied both ways |
| `copy-push` | `rclone copy LOCAL REMOTE` | nothing |
| `copy-pull` | `rclone copy REMOTE LOCAL` | nothing |
| `move-push` | `rclone move LOCAL REMOTE` | moved files in LOCAL |
| `move-pull` | `rclone move REMOTE LOCAL` | moved files on REMOTE |

`copy` and `move` never delete extra files on the destination, but like
`sync` they overwrite destination files that differ. `move` keeps the
source's directories, now empty.

Each remote is checked first (configured and reachable). A failing pair does
not stop the others, and the exit status is 1 when any pair failed. An
interrupt does: Ctrl+C or `kill` (SIGTERM) stops rclone, logs
`[WARN] [<pair>] interrupted`, runs no further pair, and exits 130 (Ctrl+C)
or 143 (SIGTERM), even when an earlier pair failed. `push`,
`pull`, `move-push`, and `move-pull` show the plan and ask for confirmation
unless `-y` or `--dry-run` is given. `--resync` is only allowed when every pair is `bisync`, and it is
never added for you.

A pair never syncs twice at once. Each run, `--dry-run` included, locks the
pair with `flock`; when another sync holds it, that pair fails at once with
the holder's PID and the lock file, and the other pairs still run:

```text
[ERR ] [documents] already syncing (PID 4242, lock /run/user/1000/rclonex/sync-documents.lock); wait for it, or stop it with 'kill 4242'
```

`kill <PID>` stops that sync: rclone gets the signal, cleans up, and the
run ends. The lock ends with the process holding it, even when that process is
killed, so the file is never in the way and never needs to be deleted.
Lock files live in `$XDG_RUNTIME_DIR/rclonex` (`RCLONEX_LOCK_DIR` changes
it). Two different pairs with the same LOCAL are not locked against each
other.

A failed `bisync` can also come from rclone's own lock: another bisync of
the same paths (for example a manual `rclone bisync`) holds it, or an
interrupted run left it behind, and rclone reports `prior lock file
found`. rclonex says so after every failed bisync and never deletes that
file; to let rclone expire old locks, add `RCLONE_ARG=--max-lock=2h` to the
pair.

Each pair's full rclone command is logged before it runs, and the plan shows
it too. A pair's `RCLONE_ARG` lines come after rclonex's own arguments.
Arguments after `--` go to rclone unchanged, last, for every listed pair: `-- -v` shows what rclone did, and `-- --force` lets
a `bisync` run past its max-delete check. See
[advanced features](advanced-features.md).

## mount and unmount

```bash
rclonex mount photos
rclonex mount photos --foreground
rclonex mount photos -- --vfs-cache-mode=full
rclonex unmount photos
```

`mount` mounts a mount pair at LOCAL with the pair's `MOUNT_*` settings, in
the background by default. LOCAL is created when missing and must be empty.
`--foreground` keeps rclone in the foreground until Ctrl+C. `unmount` uses
`fusermount3 -u` (or `fusermount -u`) and fails while files are open in the
mount. Both refuse while the pair's service is active. Arguments after `--`
go to `rclone mount` unchanged, after the `MOUNT_*` settings, so they
override them for that mount; `--daemon` is refused. The full rclone command
is logged.

### Stale mounts

If rclone stops while something still uses LOCAL (for
example Ctrl+C on `mount --foreground` while a shell is `cd`'d into it, or
rclone crashing), rclone's unmount fails and the mount stays behind with
nothing serving it: any access fails with `Transport endpoint is not
connected`. `list` shows such a pair as `stale` and `check` warns about it.
The next `rclonex mount`, `rclonex unmount`, or service start clears it
(`fusermount3 -u`, then a lazy `-uz` when it is still busy, which is safe
because no rclone process is left to flush writes).

## service

```bash
rclonex service enable photos
rclonex service status
rclonex service status --porcelain
rclonex service restart photos
rclonex service disable photos
```

Runs a mount pair permanently. See [Services](services.md).

## schedule

```bash
rclonex schedule enable documents --schedule 15m
rclonex schedule enable notes --schedule "Mon..Fri 09:00" --on-ac-power --random-delay 5m -y
rclonex schedule status
rclonex schedule disable documents
```

Syncs a sync pair on a systemd user timer: `enable` saves the options in the
pair file, shows the plan, asks (unless `-y`), and starts the timer.
`restart <pair>` applies a changed `SCHEDULE*` key, `disable <pair>`
removes the timer, and `status [<pair>] [--porcelain]` shows the next and
last runs and the last result. See [Schedules](schedule.md).

## check

```bash
rclonex check
rclonex check documents --offline
```

A read-only health check that prints one `OK`, `WARN`, `FAIL`, `SKIP`, or
`INFO` line per check. It covers rclone and its version, `fusermount3`, the
config files, each pair's remote (configured and reachable; `--offline` skips
the network), LOCAL, and `FILTER_FROM`, plus services: the user manager, each
unit, orphan units, sync pairs that still have a service, linger, and the
manager's `PATH` and `RCLONE_CONFIG`. For schedules it checks `SCHEDULE`,
units that differ from the pair file, orphan schedules, systemd 243 or
newer, `systemd-analyze`, and `notify-send`. Run it after editing a file by hand.
It exits 1 when any check fails.

## log

```bash
rclonex log documents
rclonex log documents --last
rclonex log photos -f
rclonex log documents --since today
rclonex log documents -- -o cat --no-pager
```

Shows what a pair's systemd units logged: a mount pair's service, or a sync
pair's scheduled runs and its timer. It runs `journalctl --user -u
rclonex-<pair>.service -u rclonex-<pair>.timer` and ends as that process, so
the pager, `-f`, and the exit status are journalctl's. Runs you start in a
terminal (`rclonex sync`, `rclonex mount`) are not in the journal; their
output is the terminal's.

| Option | Does |
|---|---|
| `-n`, `--lines N` | The last N lines (default 100), or `all` |
| `-f`, `--follow` | Keeps printing new lines |
| `--since T` | Starts at T, any journalctl time (`today`, `-1h`, `"2026-12-16 08:00"`) |
| `--last` | Only the latest run of the service |
| `-- ARGS...` | Passed to journalctl unchanged, last (`-- --until 10:00`, `-- -o cat`) |

- **`--last`** shows the latest run of `rclonex-<pair>.service`: every line
  with that run's invocation ID, without the timer lines. A run the
  schedule skipped (remote unreachable, pair busy) counts as a run, so
  `--last` may show only that skip; plain `rclonex log <pair>` shows the
  runs before it. For a running mount service the latest run is the
  current one, possibly days of lines: add `-n 50` or `--since`. With
  `-f`, a run that starts later is not followed. When the run cannot be
  identified, it warns and shows the recent lines instead.
- **No pair needed.** The journal keeps lines after `service disable`,
  `schedule disable`, and `remove`, so `log` only checks that the pair ID
  is valid. When there is neither a pair file nor a unit, it says so
  (check the spelling) and shows what the journal has.
- **What gets logged.** rclonex logs each run's command and result; rclone
  itself logs only notices and errors. Add `RCLONE_ARG="--verbose"` to the
  pair file to see what it transfers (see
  [advanced features](advanced-features.md#extra-flags-on-every-run-rclone_arg)).
- How long lines are kept is the system journal's setting, not rclonex's.

Exits with journalctl's status, 1 when journalctl is missing or `--last`
cannot read the journal, and 2 on a usage error.
