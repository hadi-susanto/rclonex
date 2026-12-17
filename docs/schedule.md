# Schedules

A schedule syncs a sync pair on a timer, like a scheduled folder pair in a
desktop sync app. systemd runs `rclonex sync <pair> -y` at the times you
choose, while you are logged in.

```bash
rclonex schedule enable documents --schedule 15m
rclonex schedule enable notes --schedule "Mon..Fri 09:00" --on-ac-power -y
rclonex schedule status
rclonex schedule status --porcelain
rclonex schedule disable documents
```

Schedules need only what the system already has: systemd 243 or newer (user
timers and `ExecCondition=`), `systemd-analyze` to check calendar
expressions, and `flock` for the sync lock. `notify-send` is optional; it
shows failed runs on the desktop.

## Enable, restart, disable, status

`rclonex schedule enable <pair>` saves the options you pass in the pair
file, shows the plan, and asks before it writes anything (`-y` skips the
question):

```text
[INFO] About to schedule:
  documents  push  /home/u/Documents  →  onedrive:Documents  (deletes extra files on onedrive:Documents)
    rclone sync /home/u/Documents onedrive:Documents
  schedule  15m (*-*-* *:00/15:00)
  next      Wed 2026-12-16 10:15:00 WIB, Wed 2026-12-16 10:30:00 WIB, ...
[WARN] [documents] every scheduled run syncs without asking (-y)
```

Then it writes two systemd user units in `~/.config/systemd/user` and starts
the timer:

- `rclonex-<pair>.timer` holds the schedule.
- `rclonex-<pair>.service` runs the sync. It holds no rclone flags: every
  run reads the pair file, so an edit of `REMOTE`, `LOCAL`, `FILTER_FROM`,
  or `RCLONE_ARG` applies to the next run without a restart.

Without `--schedule`, `enable` uses the pair file's `SCHEDULE`, and on a
terminal asks for one when it is not set. Running `enable` again is safe: it
rewrites only what changed.

- **`schedule restart <pair>`** rebuilds the units from the pair file and
  restarts the timer. Run it after you change a `SCHEDULE*` key with
  `rclonex edit`, or after an rclonex update changes the units (`check`
  reports units that differ). A sync that is running is not stopped.
- **`schedule disable <pair>`** stops the timer and deletes both units; a
  sync that is running finishes. The `SCHEDULE*` keys stay in the pair
  file, so `schedule enable <pair>` brings the schedule back.
- **`schedule status`** lists every schedule: enabled, next run, last run,
  the result of the last run (`success`, `exit-code`, `running`, ...), the
  `SCHEDULE` value, and whether the pair file is `ok`, `invalid`, or an
  `orphan`. `--porcelain` prints the same fields tab-separated.

Only sync pairs can have a schedule; a mount pair runs as a
[service](services.md) instead. `rclonex list` shows a sync pair's timer in
its `ENABLED` and `ACTIVE` columns and the value in `SCHEDULE`.

## `SCHEDULE` values

| Value | Runs |
|---|---|
| `15m` | Every 15 minutes, at :00, :15, :30, :45. Minutes must divide 60: 1, 2, 3, 4, 5, 6, 10, 12, 15, 20, 30. |
| `2h` | Every 2 hours, at 00:00, 02:00, ... Hours must divide 24: 1, 2, 3, 4, 6, 8, 12. |
| `1d` | Every day at midnight |
| anything else | A systemd calendar expression (`OnCalendar=`) |

An interval that does not divide evenly, such as `45m`, is refused: a timer
counts from the full hour, so "every 45 minutes" would run at :00 and :45
only. Write a calendar expression for those.

### Calendar expressions

The full form is `DayOfWeek Year-Month-Day Hour:Minute:Second`; leave out
what you don't need, and `*` means "every". A few examples next to their
cron equivalents:

| Calendar expression | Runs | cron |
|---|---|---|
| `02:30` | Every day at 02:30 | `30 2 * * *` |
| `Mon..Fri 09:00` | Weekdays at 09:00 | `0 9 * * 1-5` |
| `Sat,Sun 10:00` | Weekends at 10:00 | `0 10 * * 6,0` |
| `08,12,18:00` | At 08:00, 12:00, and 18:00 | `0 8,12,18 * * *` |
| `*:0/45` | At :00 and :45 of every hour | `0,45 * * * *` |
| `*-*-01 03:00` | The 1st of each month at 03:00 | `0 3 1 * *` |
| `Mon *-*-* 07:00` | Mondays at 07:00 | `0 7 * * 1` |

Preview any expression before you use it:

```text
systemd-analyze calendar --iterations=5 'Mon..Fri 09:00'
```

The timer holds the normalized form that `systemd-analyze` prints (for
example `*-*-* *:00/15:00` for `15m`).

## Battery and random delay

- **`--on-ac-power`** (`SCHEDULE_AC_POWER=true`) skips runs while the
  laptop is on battery. A skipped run is not a failure.
- **`--random-delay 5m`** (`SCHEDULE_RANDOM_DELAY`) waits a random time of
  up to 5 minutes before each run, so several schedules don't all start at
  once. Use `s`, `m`, or `h`; `0` means no delay.

Both can be defaults for every pair in `rclonex.conf` (`rclonex edit
--global`); a pair's own value wins, so `SCHEDULE_AC_POWER=false` or
`SCHEDULE_RANDOM_DELAY=0` in a pair file opts out. After changing a
default, run `schedule restart` for each schedule. `SCHEDULE` itself is
pair-only. See [configuration](configuration.md#defaults-in-rclonexconf).

## How a run behaves

- **Missed runs:** when the computer was off or asleep at a scheduled time,
  the timer runs once at the next login or wake-up (`Persistent=true`).
- **Offline:** before each run, rclonex checks that the remote is
  reachable. When it is not (no network yet, Wi-Fi still connecting), the
  run is skipped without a failure notice and the next one tries again.
- **Already syncing:** each sync holds a per-pair lock. When another sync
  of the pair is still running, a manual `rclonex sync` or the previous
  scheduled run, the scheduled run is skipped. A run that takes longer than
  the interval is never started twice, so that time slot is simply missed.
- **No confirmation:** every scheduled run syncs with `-y`. With `push`,
  `pull`, or `move-*`, it deletes files without asking, so check the plan
  that `enable` shows, and try `rclonex sync <pair> --dry-run` first.
- **Bisync:** the first `bisync` of a pair needs `--resync`, which a
  schedule never adds. Run `rclonex sync <pair> --resync` once yourself;
  until then every scheduled run fails. A bisync that fails later may also
  need a manual `--resync`.

## Failures

When a run fails, a desktop notification says which pair failed (with
`notify-send`; without it the notice only goes to the journal). Read the
run's output with:

```bash
rclonex log documents --last
```

`rclonex log documents` shows the last 100 lines of every run plus the
timer's start and stop lines (see [commands](commands.md#log)). rclone logs
only notices and errors; with `RCLONE_ARG="--verbose"` in the pair file it
also logs what it transfers.

To stop a run in progress, use `systemctl --user stop
rclonex-<pair>.service` (or `kill` the PID that `rclonex sync <pair>`
reports as holding the lock). rclone gets the signal once, cleans up, and
the run ends as `interrupted` without a failure notice. Units written by an
older rclonex lack `KillMode=mixed` (`check` reports them as different from
the pair file); run `schedule restart <pair>` once so a stop lets rclone
clean up.

`rclonex check` reports invalid `SCHEDULE` values, units that differ from
the pair file (run `schedule restart`), units whose rclonex path is gone
(the clone moved), and orphan schedules.

**Renaming or removing a pair file** while its schedule is enabled makes
every run fail, since the units still point to the old name. Run `rclonex
schedule disable <pair>` first; `check` reports such an orphan schedule
with that fix. `remove` refuses a pair that has a schedule, and `edit`
refuses to remove `SYNC_MODE` or `SCHEDULE` from one.

## Customizing the timer

For a setting rclonex does not offer, add a systemd drop-in:

```text
systemctl --user edit rclonex-documents.timer
```

To replace the schedule there, clear it first, because `OnCalendar=` adds
to the list:

```ini
[Timer]
OnCalendar=
OnCalendar=Mon..Fri 08:00
```

rclonex never touches drop-ins, and `check` lists them. Changes to the
units themselves are overwritten by the next `schedule enable` or
`restart`.

## Login and linger

A schedule runs while you are logged in. That is when the network you sync
over (often Wi-Fi) is up, so rclonex does not ask for linger. If you want
schedules to run without a login, run `loginctl enable-linger "$USER"`
yourself.

The timer sees the systemd user manager's environment, not your shell's.
`schedule enable` and `check` warn when rclone is not on the manager's
`PATH` or `RCLONE_CONFIG` differs; see [services](services.md).
