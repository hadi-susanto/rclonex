# 12b — `feature/schedule`

Adds `rclonex schedule`, which runs a sync pair on a timer, like the
scheduled syncs of FolderSync. It is the sync-pair counterpart of `service`
(a mount pair kept mounted): one pair file drives it, and systemd user units
run it.

```bash
rclonex add docs -r onedrive:Documents -l ~/Documents -s copy-push --schedule 15m
rclonex schedule enable docs
rclonex schedule status
rclonex schedule enable notes --schedule "Mon..Fri 09:00" --on-ac-power -y
rclonex schedule disable docs
```

```ini
# ~/.config/rclonex/pairs.d/docs.conf
REMOTE="onedrive:Documents"
LOCAL="~/Documents"
SYNC_MODE="copy-push"
SCHEDULE="15m"
SCHEDULE_AC_POWER="true"
SCHEDULE_RANDOM_DELAY="2m"
```

It needs only what the system already has: systemd timers (systemd 243 or
newer, for `ExecCondition=`), `systemd-analyze` to check schedules, and
`flock` (util-linux) for the sync lock. `notify-send` is optional.

It builds on 12a (`feature/sync-lock`): the timer runs `rclonex sync`,
whose per-pair lock (D68) keeps a scheduled run and a manual one apart.

## Files

| File | Change |
|---|---|
| `lib/schedule.sh` | New: `schedule_valid`, `schedule_to_calendar`, `schedule_next_runs`, value checks for the optional keys (D71, D72) |
| `lib/pairs.sh` | `SCHEDULE`, `SCHEDULE_AC_POWER`, `SCHEDULE_RANDOM_DELAY` in `PAIR_KEYS`; new `PAIR_SCHEDULE_KEYS`; parser accepts any non-empty value (D71); `SCHEDULE` refused in `rclonex.conf`, the other two allowed (D84); `pair_key_prompt` texts |
| `lib/systemd.sh` | Timer and schedule-service units, the `# Kind:` marker, `unit_kind`, kind filter in `unit_list_files`, templates skipped, notify template, timer state, `unit_warn_manager_env` moved from `cmd/service/enable.sh` (D70, D82) |
| `cmd/schedule.sh` | New router: `enable`, `disable`, `status`, `restart`, plus the unit-only `ready` and `notify` (D69) |
| `cmd/schedule/enable.sh`, `disable.sh`, `status.sh`, `restart.sh`, `ready.sh`, `notify.sh` | New sub-commands |
| `cmd/main.sh`, `cmd/help.sh` | Route and document `schedule`; `add`, `edit`, `list`, `check`, `remove`, `service` help updated |
| `cmd/add.sh` | `--schedule`, `--on-ac-power`, `--random-delay`; the "Run it on a schedule?" round (D80) |
| `cmd/edit.sh`, `cmd/edit/interactive.sh` | Schedule keys for sync pairs; refusals and warnings around a schedule (D80); restart warnings use `unit_mount_active` (G3) |
| `cmd/list.sh` | `ENABLED`/`ACTIVE` show the timer for a sync pair; new last column `SCHEDULE` (D81) |
| `cmd/check.sh` | Schedule checks (D81) |
| `cmd/remove.sh` | Refuses a pair with a schedule (D81) |
| `cmd/service/*.sh` | Refuse schedule units; `status` lists mount units only (D81) |
| `cmd/mount.sh`, `cmd/unmount.sh` | `unit_mount_active` instead of `unit_is_active` (G3) |
| `docs/schedule.md` | New user page (D83) |
| `README.md`, `docs/commands.md`, `docs/configuration.md`, `docs/services.md` | Links, keys, command index, `list` columns |
| `CLAUDE.md` | Commands table, keys, a "Schedules" section, the sandbox's new mocks |
| `install.sh`, `README.md` | `--uninstall` also prints `rclonex schedule disable <pair>` for each schedule unit, and the README's Uninstall paragraph says so (G4) |
| `tests/test_install.sh` | The uninstall hint lists schedules |
| `tests/lib/harness.sh` | `systemd-analyze` and `notify-send` mocks |
| `tests/test_schedule.sh`, plus `test_pairs.sh`, `test_systemd.sh`, `test_add.sh`, `test_edit.sh`, `test_list.sh`, `test_check.sh`, `test_remove.sh`, `test_service.sh` | Below |

## Commands (D69)

`cmd/schedule.sh` is a router like `cmd/service.sh` (D67). Each action is a
sub-command in `cmd/schedule/`.

| Action | Does |
|---|---|
| `enable <pair> [--schedule SPEC] [--on-ac-power] [--random-delay D] [-y]` | Writes the given keys to the pair file, shows the plan, asks, then writes the units and starts the timer |
| `disable <pair>` | Stops and disables the timer, removes both units. A sync that is running finishes. |
| `restart <pair>` | Rebuilds the units from the pair file and restarts the timer, after `rclonex edit` |
| `status [<pair>] [--porcelain]` | Next and last run of every schedule, or one pair's |
| `ready <pair>` | Unit only: `ExecCondition=` check (D77) |
| `notify <unit>` | Unit only: the failure notice (D78) |

`ready` and `notify` are listed in `rclonex help schedule` under "Used by the
units", not in the command overview. All actions except `ready` and `notify`
need the user manager (`unit_require_manager`).

### `schedule enable` (D73, D74, D75)

1. **Validate (exit 2):** one pair; `pair_require_kind <pair> sync config "run on a schedule"`; each given option value is valid (`schedule_valid`, D72 checks); the schedule is the `--schedule` value, else the pair's `SCHEDULE`; with neither and no terminal: "set SCHEDULE or pass --schedule"; no `-y` and no terminal: "confirmation required: run in a terminal or pass --yes".
2. **Checks (exit 1):** systemd 243 or newer (`systemctl --version`), since
   older versions do not know `ExecCondition=` (G5); user manager reachable; rclone available; the remote is in `rclone listremotes` (reachability is not checked: enabling offline is fine); a unit file or timer in the way that rclonex does not manage; an existing mount-kind unit for the pair.
3. **Missing schedule on a terminal:** `ask_valid_text "Schedule (15m, 1h, 1d, 02:30, Mon..Fri 09:00)" "" spec schedule_valid`.
4. **Plan** (stderr):

   ```text
   [INFO] About to schedule:
     docs  copy-push  /home/u/Documents  →  onedrive:Documents
       rclone copy /home/u/Documents onedrive:Documents
     schedule  15m (*-*-* *:00/15:00), on AC power only, random delay 2m
     next      Wed 2026-12-16 10:15:00 WIB, 10:30:00, 10:45:00
   [WARN] [docs] every scheduled run syncs without asking (-y)
   ```

   The pair line and command use the same lib calls as the `sync` plan
   (`pair_sync_mode_info`, `rclone_sync_args`, `rclone_command_line`),
   including the "(deletes ...)" note for `push`, `pull`, and `move-*`. The
   next three runs come from `schedule_next_runs`. A `bisync` pair always
   adds (D75): `[WARN] [docs] the first bisync run needs 'rclonex sync docs
   --resync'; until then every scheduled run fails`. rclonex cannot tell
   whether that run happened, so it never refuses.
5. **Confirm** for every sync mode, unless `-y`: `Enable this schedule?`
   (default no). No: warn "Cancelled; nothing was changed", exit 1.
6. **Write the keys:** the options that differ from the pair file are
   applied with `pair_apply_changes` (comments and order kept), the same way
   `edit --set` does. `--schedule` only sets `SCHEDULE`; the other keys are
   untouched unless their option is given.
7. **Write the units** (D70): the schedule service, the timer, and the
   notify template, each only when its content changed. `daemon-reload`
   after any write.
8. **Start:** `systemctl --user enable --now rclonex-<pair>.timer`. When the
   timer was already active and a unit changed, also `systemctl --user
   restart rclonex-<pair>.timer` (D76). Failure: error, journal hint, exit 1.
9. `[ OK ] [docs] schedule enabled: next run Wed 2026-12-16 10:15:00 WIB`,
   then `unit_warn_manager_env`. No linger warning (D79).

Enabling starts the timer, not a sync. To sync now, run `rclonex sync <pair>`;
the lock (D68, spec 12a) keeps it from overlapping a scheduled run.

### `schedule disable`

- One pair, valid ID (exit 2); the pair file may be missing (orphan units).
- No timer and no schedule service: `[INFO] [docs] no schedule`, exit 0.
- A unit that is not managed, or a mount-kind unit: error, exit 1
  ("[docs] has a service, not a schedule; run 'rclonex service disable
  docs'").
- `systemctl --user disable --now rclonex-<pair>.timer`. On failure keep the
  files, journal hint, exit 1.
- Remove the timer and the service file, `daemon-reload`. A sync that is
  running is not stopped; it finishes in the background.
- Remove the notify template when no schedule timer is left.
- The `SCHEDULE*` keys stay in the pair file, so `schedule enable <pair>`
  restores the schedule.

### `schedule restart` (D76)

- One pair; `pair_require_kind ... sync`; `SCHEDULE` set and valid (exit 2).
- No managed schedule units: "[docs] has no schedule; run 'rclonex schedule
  enable docs'", exit 1.
- Rewrites the units from the pair file, `daemon-reload` when changed, then
  `systemctl --user restart rclonex-<pair>.timer`. A running sync is not
  interrupted: only the timer restarts.
- No confirmation: the consent from `enable` covers the pair, and the sync
  mode is read from the pair file on every run anyway (see D80 for the
  warning `edit` prints when the mode changes).

### `schedule status` (D82)

```text
PAIR   ENABLED  NEXT RUN                      LAST RUN                      RESULT   SCHEDULE  PAIR FILE  MANAGED
docs   enabled  Wed 2026-12-16 10:15:00 WIB   Wed 2026-12-16 10:00:01 WIB   success  15m       ok         yes
notes  enabled  Thu 2026-12-17 09:00:00 WIB   -                             -        Mon..Fri 09:00  ok   yes
```

- Rows come from `unit_list_files files schedule` (timers), or the one
  pair's.
- `ENABLED`: `systemctl --user is-enabled` of the timer.
- `NEXT RUN`, `LAST RUN`: the timer's `NextElapseUSecRealtime` and
  `LastTriggerUSec` from `systemctl --user show`, as systemd prints them,
  `-` when empty.
- `RESULT`: `running` while the service is `activating`, else the service's
  `Result` (`success`, `exit-code`, ...), `-` before the first run.
- `SCHEDULE`: the pair file's value; `PAIR FILE` and `MANAGED` as in
  `service status`.
- `--porcelain`: the same fields tab-separated in that order, no header, no
  colors; new fields are only appended.
- Without schedules: `[INFO] No rclonex schedules (see 'rclonex schedule
  enable')`, exit 0.

### `schedule ready` (D77)

The service's `ExecCondition=`. Exit 0 runs the sync; exit 1 skips this run
without failing the unit (no failure notice).

- Exit 1 only when the remote is in `rclone listremotes` and is
  unreachable, logging `[WARN] [docs] remote 'onedrive' unreachable;
  skipping this run`. This covers a laptop that is offline or still
  connecting to Wi-Fi.
- Exit 1 also when another sync holds the pair's lock (D68), for example a
  manual `rclonex sync docs` that is still running: `[WARN] [docs] already
  syncing (PID 4242); skipping this run`. It tries `lock_acquire` and
  releases at once; `sync` takes the lock again a moment later, and if it
  loses that race it fails as today (G1).
- Every other problem (invalid pair, missing remote, LOCAL is a mount
  point) exits 0, so `sync` runs, fails with its own error, and the failure
  notice fires.

### `schedule notify` (D78)

The `ExecStart=` of `rclonex-notify@.service`. The argument is the failed
unit's name (`%i`, for example `rclonex-docs.service`).

- With `notify-send` on `PATH`: `notify-send --app-name=rclonex "rclonex:
  sync of docs failed" "See: journalctl --user -u rclonex-docs.service"`.
- Without it, or when it fails: `[WARN]` with the same text (it lands in the
  journal), exit 0, so the notice unit never fails itself.

## Units (D70)

Same names as a service (confirmed): a pair is either a sync pair or a mount
pair, never both, so `rclonex-<pair>.service` is free for a sync pair, and a
timer starts the service of the same name. The second line marks the kind:

```ini
# Managed by rclonex
# Kind: schedule
[Unit]
Description=rclonex sync: docs
OnFailure=rclonex-notify@%n.service
ConditionACPower=true

[Service]
Type=oneshot
ExecCondition=/home/u/apps/rclonex/rclonex schedule ready docs
ExecStart=/home/u/apps/rclonex/rclonex sync docs -y
SuccessExitStatus=130 143
```

```ini
# Managed by rclonex
# Kind: schedule
[Unit]
Description=rclonex schedule: docs

[Timer]
OnCalendar=*-*-* *:00/15:00
Persistent=true
RandomizedDelaySec=2m

[Install]
WantedBy=timers.target
```

```ini
# Managed by rclonex
# Kind: notify
[Unit]
Description=rclonex failure notice: %i

[Service]
Type=oneshot
ExecStart=/home/u/apps/rclonex/rclonex schedule notify %i
```

- `ConditionACPower=true` only when `SCHEDULE_AC_POWER=true`;
  `RandomizedDelaySec=` only when `SCHEDULE_RANDOM_DELAY` is set.
- `OnCalendar=` holds the normalized form from `schedule_to_calendar`.
- `Persistent=true`: a run missed while the machine was off or logged out
  happens once at the next login.
- `AccuracySec=` keeps systemd's default (1 minute), which lets systemd
  batch wake-ups; schedules are minute-precise anyway.
- `SuccessExitStatus=130 143`: a run stopped by SIGINT or SIGTERM (logout,
  `systemctl --user stop`, shutdown) is not a failure, so it sends no
  failure notice. rclone exits 130/143 when it catches those signals; 12c
  makes `sync` keep that status on purpose (G2).
- The schedule service has no `[Install]`: only the timer starts it, so it
  is never enabled on its own.
- The paths are escaped with `unit_escape_arg` like a service's `ExecStart`.
- Writes follow the service rules: temp file in the unit directory, `ln` for
  a new file, `mv -f` over a managed one, unchanged files are not rewritten,
  and nothing without the `# Managed by rclonex` marker is touched.

`lib/systemd.sh`:

- Every unit rclonex writes gets the kind line, `rclonex service` units
  included (`# Kind: mount` right after the marker).
- `unit_kind <file>` prints `mount`, `schedule`, or `notify`: the
  `# Kind:` line, else `mount` (service units written before this branch
  have no kind line and keep working).
- An older service unit gets the line the next time `service enable` writes
  it; for a running service that is the existing "the unit changed while
  running; run 'rclonex service restart'" warning. Nothing rewrites it on
  its own, since a restart unmounts.
- `unit_list_files <files_name> [kind]` skips names containing `@` (pair IDs
  never do, so templates are never taken for pairs), and with a kind keeps
  only those units; for `schedule` it lists the timers.
- `unit_mount_active <pair>` succeeds only when the pair's unit is a mount
  unit (by `unit_kind`) and is active. Every caller that means "the mount
  is running" uses it instead of `unit_is_active` (G3): `mount`,
  `unmount`, and the two `edit` warnings. A schedule service is active only
  while a scheduled sync runs, and must not read as a mount.
- `unit_name <pair> [suffix]` and `unit_path <pair> [suffix]` take
  `service` (default) or `timer`.
- Users customize a timer with `systemctl --user edit rclonex-<pair>.timer`.
  The drop-in survives rclonex rewrites, since rclonex only writes the main
  file; `check` reports drop-ins as INFO.

## Pair keys (D71, D72)

| Key | Values | Meaning |
|---|---|---|
| `SCHEDULE` | interval or calendar expression | When `schedule enable` runs the pair. No default. |
| `SCHEDULE_AC_POWER` | `true` or `false` (default `false`) | Skip runs while on battery (`ConditionACPower=true`) |
| `SCHEDULE_RANDOM_DELAY` | `<n>s`, `<n>m`, `<n>h`, or `0` (none) | Random delay before each run (`RandomizedDelaySec=`) |

- **Sync pairs only** (`PAIR_SCHEDULE_KEYS`). In a mount pair's file they
  are ignored with a `check` WARN, like `MOUNT_*` keys in a sync pair (D46).
  `add` and `edit` refuse them for a mount pair.
- **Defaults (D84):** `rclonex.conf` may set `SCHEDULE_AC_POWER` and
  `SCHEDULE_RANDOM_DELAY` (`PAIR_GLOBAL_KEYS`); `SCHEDULE` is pair-only
  ("not allowed here"). A pair opts out with `SCHEDULE_AC_POWER=false` or
  `SCHEDULE_RANDOM_DELAY=0`. The units hold the merged values, so `edit
  --global` lists every schedule to `schedule restart` after a `SCHEDULE*`
  change, and `check` reports the units that differ.
- **The pair file is the source of truth** (confirmed): the units are built
  from it on `enable` and `restart`, and `check` warns when they differ.
- **Parsing does not run systemd** (D71): the parser only requires a
  non-empty value, so `list` and `sync` never start `systemd-analyze`. The
  full check (`schedule_valid`) runs in `add`, `edit`, `check`, and
  `schedule enable`/`restart`.

### `SCHEDULE` format (D71)

`schedule_to_calendar <spec> <result_name>` (`lib/schedule.sh`):

| Spec | Calendar | Allowed values |
|---|---|---|
| `<n>m` | `*-*-* *:00/<n>:00` | `n` divides 60: 1, 2, 3, 4, 5, 6, 10, 12, 15, 20, 30 |
| `<n>h` | `*-*-* 00/<n>:00:00` | `n` divides 24: 1, 2, 3, 4, 6, 8, 12 |
| `1d` | `*-*-* 00:00:00` | only 1 |
| anything else | the normalized spec | must pass `systemd-analyze calendar` |

- An interval that does not divide evenly (`45m`, `5h`, `2d`) is refused
  with "use a calendar expression instead, for example '*:0/45' runs at :00
  and :45".
- A shorthand maps straight to its normalized expression (the table above)
  without running `systemd-analyze`; anything else becomes the normalized
  form `systemd-analyze calendar` prints. That is what the timer holds.
- `<n>m` does not parse as a calendar expression, so the two forms never
  overlap.
- `schedule_next_runs <calendar> <count> <result_name>`: the next runs from
  `systemd-analyze calendar --iterations=<count>`.
- `schedule_valid <spec>`: returns 0 when `schedule_to_calendar` accepts it,
  for `ask_valid_text`.
- `SCHEDULE_RANDOM_DELAY` matches `^[1-9][0-9]*[smh]$`;
  `SCHEDULE_AC_POWER` is `true` or `false`. These two are plain value
  checks in `pair_validate_value` (`lib/pairs.sh`), so the parser applies
  them; only `SCHEDULE` needs `lib/schedule.sh`.

## `add`, `edit`, and the pair kind (D80)

- **`add`:** `--schedule SPEC`, `--on-ac-power`, `--random-delay D` set the
  keys. They need a sync mode, like the mount flags need none (D40). On a
  terminal, a sync pair added without them gets "Run it on a schedule?"
  (default no); yes asks `SCHEDULE` (`schedule_valid`), then AC power
  (`ask_confirm`, default no) and the random delay (empty leaves it unset).
  When `SCHEDULE` was set, `add` ends with `[INFO] Enable it with 'rclonex
  schedule enable <pair>'`. `add` never enables a schedule.
- **`edit` interactive:** for a sync pair, the three keys after
  `SYNC_MODE`; for a mount pair none. Choosing no sync mode removes them,
  as choosing one removes the mount keys.
- **`edit --set`/`--unset`:** the same checks as `add`.
- **With a schedule** (managed schedule units exist):
  - removing `SYNC_MODE` is refused: "[docs] has a schedule; run 'rclonex
    schedule disable docs' before removing SYNC_MODE" (exit 1);
  - unsetting `SCHEDULE` is refused the same way;
  - changing any `SCHEDULE*` key saves, then warns "[docs] run 'rclonex
    schedule restart docs' to apply the new schedule";
  - changing `SYNC_MODE` saves; when the new mode deletes files (`push`,
    `pull`, `move-*`), it warns "[docs] its schedule now runs <mode>, which
    deletes <what>, without asking".
- The existing D15 rule stays: adding `SYNC_MODE` to a pair with a
  mount-kind unit is refused.
- `edit --global` lists running mount services only (`unit_mount_active`).
- For a sync pair, the "its service is running; run 'rclonex service
  restart'" warning never appears; only the schedule warnings above do.
  Edits of other keys need no restart, since every run reads the pair file
  (G3).

## `list`, `check`, `remove`, `service` (D81)

- **`list`:** for a sync pair, `ENABLED` and `ACTIVE` show the timer
  (`enabled`/`active` means scheduled); for a mount pair, the service as
  today. A new last column `SCHEDULE` shows the pair's value or `-`;
  `--porcelain` appends it as the 9th field (empty for none).
- **`check`:**
  - FAIL: a sync pair with a mount-kind unit (existing D47 check, now by
    kind); a mount pair with schedule units; an invalid `SCHEDULE`,
    `SCHEDULE_AC_POWER`, or `SCHEDULE_RANDOM_DELAY`; a schedule unit whose
    `ExecStart` path is missing (repo moved).
  - FAIL: systemd older than 243 while schedule units exist (G5).
  - WARN: `SCHEDULE*` keys in a mount pair; schedule units that differ from
    what the pair file builds ("run 'rclonex schedule restart <pair>'");
    orphan schedule units, with the fix: "orphan schedule (no pair file;
    every run fails): run 'rclonex schedule disable <pair>'" (G7); `systemd-analyze` missing.
  - INFO: `SCHEDULE` set but no schedule enabled; a drop-in for the timer;
    `notify-send` missing ("failed runs are only in the journal").
- **`remove`:** refuses while schedule units exist: "[docs] has a schedule;
  run 'rclonex schedule disable docs' first".
- **`mount`, `unmount`:** use `unit_mount_active` (G3). `unmount` is not
  affected by a running scheduled sync and still clears a stale mount at a
  sync pair's LOCAL; `mount` already refuses sync pairs.
- **`service`:** `status` lists mount units only. `disable` and `restart`
  refuse a schedule unit, pointing to `schedule disable`/`restart`.
  `enable` already refuses sync pairs.

## Environment and linger (D79)

- `unit_warn_manager_env` (moved from `cmd/service/enable.sh`) runs after
  `schedule enable`: rclone's directory on the manager's `PATH`, and
  `RCLONE_CONFIG`.
- No linger warning: a schedule is meant to run in a logged-in session,
  where the network (often Wi-Fi) is up. `check` keeps its linger line.

## Docs (D83)

- `docs/schedule.md`: what a schedule is; enable/disable/restart/status
  with examples; the `SCHEDULE` formats; a short `OnCalendar` primer with a
  cron comparison table and `systemd-analyze calendar --iterations=5 '...'`
  to preview; AC power and random delay; the lock; the bisync first run;
  failure notices and the journal; customizing with `systemctl --user edit`
  (an empty `OnCalendar=` first to replace the schedule); a run that is
  still going at the next scheduled time is not started twice, so that
  slot is skipped (G6); renaming or removing a scheduled pair's file makes
  every run fail until `schedule disable` (G7).
- Every `rclonex` line in its bash blocks must pass `tests/test_docs.sh`
  (the harness mocks `systemd-analyze`).
- `README.md`: a docs-table row and one quick-start line;
  `docs/commands.md`: the index and a short `schedule` section linking to
  `schedule.md`; `docs/configuration.md`: the three keys;
  `docs/services.md`: a line pointing to schedules for sync pairs.

## Decisions

| # | Decision | Status |
|---|---|---|
| D69 | `schedule enable\|disable\|status\|restart`, mirroring `service`, as sub-commands (D67); plus `ready` and `notify` for the units | Confirmed |
| D70 | Units `rclonex-<pair>.service` + `rclonex-<pair>.timer`, a second `# Kind:` marker line on every unit (`mount`, `schedule`, `notify`; none means mount), a shared `rclonex-notify@.service` template; units with `@` are never pair units | Confirmed |
| D71 | `SCHEDULE` is an interval (`<n>m` dividing 60, `<n>h` dividing 24, `1d`) or a calendar expression, normalized into `OnCalendar=`; checked by `lib/schedule.sh`, not by the parser | Confirmed |
| D72 | `SCHEDULE_AC_POWER` (`true`/`false`) and `SCHEDULE_RANDOM_DELAY` (`<n>s\|m\|h`) are pair keys; sync pairs only (pair files only until D84) | Confirmed |
| D84 | `rclonex.conf` may set `SCHEDULE_AC_POWER` and `SCHEDULE_RANDOM_DELAY` as defaults; `SCHEDULE_RANDOM_DELAY=0` means none so a pair can opt out | Confirmed |
| D73 | `schedule enable` always shows the plan and asks, for every sync mode, unless `-y`; exit 2 without a terminal | Confirmed |
| D74 | `enable` options are written to the pair file first; a missing `SCHEDULE` is asked on a terminal, else exit 2; no default schedule | Confirmed |
| D75 | `bisync` always warns at `enable` that the first run needs `--resync`; never refuses | Confirmed |
| D76 | `restart` rebuilds the units from the pair file and restarts only the timer; `enable` restarts an active timer whose units changed | Confirmed |
| D77 | `ExecCondition=rclonex schedule ready <pair>` skips a run only when a configured remote is unreachable | Confirmed |
| D78 | `OnFailure=` starts `rclonex-notify@%n.service`, which runs `notify-send` when present | Confirmed |
| D79 | No linger warning in `schedule enable` | Confirmed |
| D80 | `add`/`edit` handle the schedule keys; removing `SYNC_MODE` or unsetting `SCHEDULE` with a schedule is refused; schedule edits warn to restart; a mode that now deletes files warns | Confirmed |
| D81 | `list` shows the timer in `ENABLED`/`ACTIVE` for sync pairs and appends `SCHEDULE`; `check`, `remove`, `service` know the unit kind | Confirmed |
| D82 | `status` columns and porcelain order as above; times as systemd prints them | Confirmed |
| D83 | `docs/schedule.md` with a timer primer and cron table | Confirmed |

### Questions

| # | Question | Proposal | Status |
|---|---|---|---|
| Q1 | Unit-only actions (D69, D77, D78) | `schedule ready <pair>` as `ExecCondition=` and `schedule notify <unit>` for the failure notice, listed in help under "Used by the units" | Confirmed |
| Q2 | When `ready` skips a run (D77) | Only when a configured remote is unreachable; every other problem lets `sync` run and fail loudly | Confirmed |
| Q3 | Telling schedule units from mount units (D70) | Second marker line on every unit rclonex writes: `# Kind: mount` (service), `# Kind: schedule`, `# Kind: notify`; a unit without the line counts as mount | Confirmed |
| Q4 | Failure notice unit (D70, D78) | One shared `rclonex-notify@.service` template, written by `enable`, removed with the last schedule; unit names with `@` are never pairs | Confirmed |
| Q5 | Interval shorthand (D71) | `<n>m` with n dividing 60, `<n>h` with n dividing 24, `1d`; anything else must be a calendar expression; parsing never runs `systemd-analyze` | Confirmed |
| Q6 | Optional key names and values (D72) | `SCHEDULE_AC_POWER=true\|false` (default false), `SCHEDULE_RANDOM_DELAY=<n>s\|m\|h`; enable flags `--on-ac-power`, `--random-delay D` | Confirmed |
| Q7 | Applying changes (D76) | `restart` rebuilds the units from the pair file and restarts only the timer (never a running sync); `enable` also restarts an active timer whose units changed | Confirmed |
| Q8 | `add`/`edit` (D80) | Keys only for sync pairs; "Run it on a schedule?" round in `add`; with a schedule enabled, removing `SYNC_MODE` or unsetting `SCHEDULE` is refused, other schedule edits warn to restart, a switch to a deleting mode warns | Confirmed |
| Q9 | `list` (D81) | For sync pairs `ENABLED`/`ACTIVE` show the timer; new last column `SCHEDULE` (9th porcelain field) | Confirmed |
| Q10 | `status` (D82) | `PAIR ENABLED NEXT RUN LAST RUN RESULT SCHEDULE PAIR FILE MANAGED`; times as systemd prints them; `RESULT` is `running` or the service's `Result` | Confirmed |

### Gaps found in review

| # | Gap | Resolution | Status |
|---|---|---|---|
| G1 | A manual sync holding the lock made the scheduled run fail and alert | `ready` skips the run when the pair's lock is held | Confirmed |
| G2 | Logout or `systemctl stop` (SIGTERM) failed the unit and alerted | `SuccessExitStatus=130 143` in the schedule service | Confirmed |
| G3 | Callers that treat every `rclonex-<pair>.service` as a mount (`mount`, `unmount`, `edit` warnings) | `unit_mount_active <pair>` (mount kind and active) replaces `unit_is_active` in those callers | Confirmed |
| G4 | `install.sh --uninstall` only mentioned services | Also prints `schedule disable` per schedule; README updated | Confirmed |
| G5 | `ExecCondition=` needs systemd 243 | `enable` refuses older systemd; `check` FAILs when schedules exist | Confirmed |
| G6 | A run still going at the next slot | Documented: systemd skips that slot | Confirmed |
| G7 | A renamed pair file makes every run fail | Alerts stay; `check` names the fix (`schedule disable`) | Confirmed |

## Tests

The harness adds `systemd-analyze` and `notify-send` to `HARNESS_MOCKS`.

- `test_schedule.sh`: the router (actions, help, options before the action);
  `enable` writes the expected service, timer, and notify template
  (`ConditionACPower`/`RandomizedDelaySec` only when set) and calls
  `daemon-reload` and `enable --now`; options are written to the pair file
  with comments kept; the plan shows the command, the schedule, the next
  runs, and the delete note; confirmation needed without a terminal exits
  2, "no" exits 1 and changes nothing; the bisync warning; refuses mount
  pairs, unmanaged units, and a pair with a mount unit; re-enable without
  changes writes nothing; a changed active timer is restarted; `disable`
  removes both units and the template with the last schedule, keeps the
  keys, keeps the files when stopping fails; `restart`; `status` table and
  porcelain from mocked `systemctl show` replies; `ready` exits 1 for an
  unreachable configured remote and for a held lock, 0 otherwise; the unit
  has `SuccessExitStatus=130 143`; `enable` refuses systemd older than
  243; `notify` with and without
  `notify-send`.
- `test_pairs.sh`: the new keys parse; refused in `rclonex.conf`;
  `schedule_to_calendar` table, refusals, and normalization (mocked
  `systemd-analyze`); `schedule_valid`.
- `test_systemd.sh`: `unit_kind`, `unit_list_files` kind filter and `@`
  skip, timer paths.
- `test_add.sh`, `test_edit.sh`: flags, the terminal round, refusals with a
  schedule, the restart and delete-mode warnings.
- `test_list.sh`, `test_check.sh`, `test_remove.sh`, `test_service.sh`: the
  D81 items.
- G3, with an active schedule unit: `unmount` of the pair says nothing
  about a service; `edit` of the pair prints no service restart warning;
  `edit --global` does not list it. `test_systemd.sh`: `unit_mount_active`
  for mount, schedule, and kind-less units.
- `test_docs.sh`: `docs/schedule.md` examples run.
