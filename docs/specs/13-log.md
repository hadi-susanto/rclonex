# 13 — `feature/log`

Adds `rclonex log <pair>`, which shows what a pair's units logged: the
mount service of a mount pair, or the scheduled syncs (and the timer) of a
sync pair. It is a thin wrapper around `journalctl --user`, the place where
systemd already keeps that output.

```bash
rclonex log docs                 # last 100 lines, timer included
rclonex log docs --last          # only the latest run
rclonex log photos -f            # follow a mount service
rclonex log docs --since today
rclonex log docs -- -o cat --no-pager
```

Manual runs (`rclonex sync`, `rclonex mount` in a terminal) are not in the
journal: their output goes to the terminal that started them, so `log` does
not cover them (D89).

It builds on 12b (`feature/schedule`): both kinds of unit are named
`rclonex-<pair>.service`, so one query covers mount and schedule pairs.

## Files

| File | Change |
|---|---|
| `cmd/log.sh` | New command (D86–D90) |
| `lib/systemd.sh` | New `unit_last_invocation <pair>` (D88); `unit_journal_hint` points to `rclonex log` (D91) |
| `cmd/schedule/notify.sh` | Notice body points to `rclonex log <pair> --last` (D91) |
| `cmd/main.sh`, `cmd/help.sh` | Route and document `log` |
| `docs/commands.md` | New `log` section; exit codes |
| `docs/services.md`, `docs/schedule.md` | "Logs" sections use `rclonex log`; the `--verbose` tip (D89) |
| `docs/advanced-features.md` | `RCLONE_ARG="--verbose"` recommended for units (D89) |
| `README.md` | Command index, if it lists commands |
| `CLAUDE.md` | Commands table, layout (`cmd/log.sh`), the sandbox's new `journalctl` mock |
| `docs/specs/README.md` | Row 13 and the decisions |
| `tests/lib/harness.sh`, `tests/mocks/mock`, `tests/AGENTS.md` | `journalctl` mock |
| `tests/test_log_command.sh`, `tests/test_systemd.sh`, `tests/test_schedule.sh`, `tests/test_service.sh` | Below |

## Command (D86)

```
rclonex log <pair> [-f|--follow] [-n|--lines N] [--since TIME] [--last] [-- <journalctl args>...]
```

`cmd/log.sh` is a plain command (no sub-commands): `__parse_args` → help →
`__validate_options` → `main`, which ends with `exec journalctl ...`, like
`mount --foreground` ends with `exec rclone`. The pager, `-f`, Ctrl+C, and
the exit status are journalctl's own.

| Option | journalctl gets | Notes |
|---|---|---|
| (none) | `-n 100` | journalctl alone starts at the oldest entry |
| `-n`, `--lines N` | `-n N` | N is a positive integer or `all`, else exit 2 |
| `-f`, `--follow` | `-f` | |
| `--since TIME` | `--since TIME` | Not checked; journalctl reports a bad value |
| `--last` | invocation matches (D88) | No default `-n`; an explicit `-n` still applies |
| `-- ARGS...` | `ARGS...` last, unchanged | Not checked, like `sync`/`mount` (D53) |

Only the spaced forms are accepted (`-n 20`, `--since today`); there is no
`--lines=N`/`--since=T` form and no `--until` (`-- --until T` covers it,
D90).

Validation (exit 2): exactly one pair, matching `pair_valid_id`; unknown
options before `--` (`--lines=20` included); a second pair. `journalctl`
missing → error, exit 1. `rclone` is not needed.

### Units queried (D87)

```bash
journalctl --user -u rclonex-<pair>.service -u rclonex-<pair>.timer -n 100 [--since T] [-f] [ARGS...]
```

- Both `-u` are always passed; journalctl ORs them. A mount pair has no
  timer, so the second one matches nothing. No unit or pair file lookup is
  needed, so the command works the same before and after `schedule
  disable`.
- The timer only logs `Started`/`Stopped` (login, logout, `schedule
  enable`/`disable`), about two lines per boot. It logs nothing per trigger:
  the service's `Starting ...` line marks each run. The timer lines explain
  a missing run (timer stopped, machine off).
- The `rclonex-notify@...` instance is left out: it only says a notice was
  sent, and its name (`rclonex-notify@rclonex-<pair>.service.service`) adds
  nothing the service's failure lines do not show.

Sample, a `copy-push` schedule:

```text
Dec 16 14:30:22 host systemd[2072]: Started rclonex-pc-temp.timer - rclonex schedule: pc-temp.
Dec 16 15:45:06 host systemd[2072]: Starting rclonex-pc-temp.service - rclonex sync: pc-temp...
Dec 16 15:45:09 host rclonex[21714]: [INFO] [pc-temp] copy-push /data/pc-temp → pcloud:99-temporary
Dec 16 15:45:09 host rclonex[21714]: [INFO] [pc-temp] rclone copy /data/pc-temp pcloud:99-temporary --verbose
Dec 16 15:45:11 host rclone[21785]: INFO  : There was nothing to transfer
Dec 16 15:45:11 host rclonex[21714]: [ OK ] [pc-temp] copy-push done
Dec 16 15:45:11 host systemd[2072]: Finished rclonex-pc-temp.service - rclonex sync: pc-temp.
Dec 16 16:58:57 host systemd[2072]: Stopped rclonex-pc-temp.timer - rclonex schedule: pc-temp.
```

### No pair file needed (D87)

The journal keeps entries after `service disable`, `schedule disable`, and
`remove`, and those runs are often the ones to read. So `log` checks only
the pair ID. When neither the pair file nor `rclonex-<pair>.service` exists,
it logs `[INFO] [<pair>] no pair file and no unit; showing past journal
entries` (catches typos) and runs journalctl anyway. An empty result is
journalctl's `-- No entries --`, exit 0.

### `--last` (D88)

Shows only the latest run of `rclonex-<pair>.service` (a scheduled sync, or
a mount service since its last start). Timer lines are not included.

Every entry of one run carries the same invocation ID: rclonex's and
rclone's lines in `_SYSTEMD_INVOCATION_ID`, the manager's `Starting`/
`Finished`/`Consumed` lines in `USER_INVOCATION_ID`.

1. `unit_last_invocation <pair> <result_name>` runs
   `journalctl --user -u rclonex-<pair>.service -n 20 -o export
   --output-fields=_SYSTEMD_INVOCATION_ID,USER_INVOCATION_ID --no-pager`
   and stores the ID of the newest entry that has one (either field,
   matching `^[0-9a-f]{32}$`). Reading 20 entries, not 1, covers a newest
   line that carries no ID.
2. `log` then runs
   `exec journalctl --user _SYSTEMD_INVOCATION_ID=<id> + USER_INVOCATION_ID=<id> [-n N] [--since T] [-f] [ARGS...]`
   (`+` is OR in journalctl).

| Lookup | `unit_last_invocation` returns | `log --last` does |
|---|---|---|
| ID found | 0 | Shows that run |
| journalctl fails | 1 | Error, exit 1 |
| No entries | 2 | `[INFO] [<pair>] no runs of rclonex-<pair>.service in the journal`, exit 0 |
| Entries, none of the 20 with an ID | 3 | `[WARN] [<pair>] cannot find the latest run (no invocation ID); showing recent lines`, then the plain query (as `rclonex log <pair>`, with the user's `-n`, `--since`, `-f`, and `--` args) |

Every line a unit's processes write gets `_SYSTEMD_INVOCATION_ID`, and the
manager's lines get `USER_INVOCATION_ID` (systemd 232 and later), so return
3 only happens on unusual setups (imported entries); the fallback still
shows the run, mixed with older lines.

**Skipped runs (G1).** A run that `schedule ready` skipped (remote
unreachable, lock held) is a run with its own ID, so `--last` shows that
skip and its reason, not the last real sync. That is what happened last;
the help says so. Plain `rclonex log <pair>` shows earlier runs.

**Active mount (G3).** For a running mount service the latest run is the
current one, so `--last` shows everything since the mount started, possibly
days of lines. `-n` and `--since` still apply (`--last -n 50`); the docs
say so.

Not used: `systemctl --user show -p InvocationID` is empty once the unit is
unloaded (a oneshot after a reboot, before its next run), and
`journalctl --invocation=` needs systemd 257 (Ubuntu 24.04 ships 255).

`--last -f` follows the latest run; when a new run starts it is not
followed (it has a new ID). The help says so.

## Help text

```
Usage: rclonex log <pair> [options] [-- <journalctl args>...]

Show what the pair's systemd units logged: its mount service, or its
scheduled syncs and timer. Runs journalctl --user. Manual runs in a
terminal are not in the journal.

Options:
  -n, --lines N    Show the last N lines (default 100, or all)
  -f, --follow     Keep printing new lines
      --since T    Start at T (journalctl time: today, -1h, 2026-12-16 08:00)
      --last       Only the latest run of the service, a skipped one
                   included (with -f, a new run is not followed)
  -h, --help       Show this help

Arguments after -- go to journalctl unchanged.
Tip: RCLONE_ARG="--verbose" in the pair file makes rclone log what it does.

Exit codes: journalctl's status; 1 when journalctl is missing or --last
cannot read the journal; 2 on a usage error.
```

## Hints point to `log` (D91)

- `unit_journal_hint`: `see 'rclonex log <pair> --last' for details`.
- `schedule notify` body: `See: rclonex log <pair> --last` (the pair comes
  from `unit_pair_name` on the unit; an unknown unit keeps the journalctl
  form).
- The docs replace `journalctl --user -u rclonex-<pair>` with
  `rclonex log <pair>` and mention journalctl once as what it runs.

## Docs (D89)

- `docs/commands.md`: a `log` section (options, the units it reads, `--last`
  with skipped runs and active mounts, manual runs not included, exit
  codes).
- `docs/services.md`, `docs/schedule.md`, `docs/advanced-features.md`: a tip
  recommending `RCLONE_ARG="--verbose"`. Without it rclone logs only
  notices and errors, so a successful run shows only rclonex's own lines. On
  a mount, `--verbose` also logs every upload and cache cleanup, which is
  more lines but no harm.
- Journal retention (`journald.conf`, volatile storage) is the system's
  business; the docs say entries may be rotated away, nothing more.

## Out of scope

- Logging manual runs to the journal (`logger`, `systemd-cat`).
- Severity levels for rclonex's lines (all land at `info`; `-p err` does not
  filter them).
- A `check` item for journal storage.
- Several pairs in one call.

## Decisions

Numbered after D85 (12c).

| # | Decision | Status |
|---|---|---|
| D86 | `rclonex log <pair>` (named `log`) runs `exec journalctl --user` for the pair's units; pager, follow, and exit status are journalctl's | Confirmed |
| D87 | It always queries `rclonex-<pair>.service` and `rclonex-<pair>.timer`, not the notify instance, and needs neither the pair file nor a unit (only a valid ID), so past runs stay readable after `disable`/`remove`; an INFO line when neither exists | Confirmed |
| D88 | `--last` shows the latest service run by the newest entry's `_SYSTEMD_INVOCATION_ID`/`USER_INVOCATION_ID`, not `systemctl show` (empty after reboot) or `--invocation=` (systemd 257) | Confirmed |
| D89 | Manual runs are not covered; no severity levels; the docs recommend `RCLONE_ARG="--verbose"` for units | Confirmed |
| D90 | Options: `-n/--lines` (default 100, or `all`), `-f/--follow`, `--since`, `--last`, and `--` passthrough to journalctl, unchecked; spaced forms only (no `--lines=N`), no `--until` | Confirmed |
| D91 | `unit_journal_hint` and the `schedule notify` body point to `rclonex log <pair> --last` instead of raw journalctl | Confirmed |

Gaps settled with D88: `--last` includes a run skipped by `schedule ready`
(G1); the lookup reads 20 entries, and with no ID among them warns and
falls back to the plain query (G2); on an active mount it shows the whole
current run (G3).

## Tests

`journalctl` joins `HARNESS_MOCKS`. The mock keys replies by the first
argument without a leading `-` or a `/`, so `-u` comes before `-n` in every
call (the lookup's key is `journalctl.rclonex-<pair>.service`).

`tests/test_log_command.sh` (`tests/test_log.sh` already covers `lib/log.sh`):

- `log docs` → `journalctl --user -u rclonex-docs.service -u rclonex-docs.timer -n 100`.
- `-n 20`, `-n all`, `-f`, `--since today`, and `-- -o cat` map as in the
  table; `--` args come last, in order.
- `-n 0`, `-n x`, `--lines=20`, `--until x`, a missing pair, two pairs, a
  bad ID, an unknown option → exit 2, no journalctl call.
- No pair file and no unit → INFO line, journalctl still called. A pair file
  only, or a unit only → no INFO line.
- `--last`: lookup call is `-n 20`; reply with `USER_INVOCATION_ID=<32
  hex>` → second call with both matches and no `-n`; the same with
  `_SYSTEMD_INVOCATION_ID`; `--last -n 5` keeps `-n 5`.
- `--last` where the newest entry has no ID and an older one does → the
  older entry's ID is used.
- `--last` with an empty reply → INFO "no runs", exit 0, one call. Lookup
  status 1 → error, exit 1.
- `--last` with entries but no ID → WARN, second call is the plain unit
  query with the user's options (default `-n 100`).
- `unit_last_invocation` (`tests/test_systemd.sh`): returns 0/1/2/3 as in
  the table.
- `journalctl` missing (`mock_missing journalctl`) → exit 1.
- `help log`, `log help`, `log -h` print the help.

`tests/test_schedule.sh`, `tests/test_service.sh`: the hint and notice
assertions change to `rclonex log <pair> --last` (D91).

`tests/test_docs.sh` runs the new `rclonex log` examples against the mocks.
