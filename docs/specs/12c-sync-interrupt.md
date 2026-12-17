# 12c — `fix/sync-interrupt`

Today Ctrl+C during `rclonex sync a b` stops only the current pair: `sync`
reports it as a failure and goes on with the next pair. And `kill <pid>` on
a running `sync`, the hint printed when a pair is locked, stops Bash but not
rclone. After this branch, an interrupt stops the whole `sync`, rclone
included (D85).

## Why

### Ctrl+C moves on to the next pair

The terminal sends SIGINT to the whole foreground process group, so both
`sync.sh` and rclone get it (they share a group: the entrypoint and the
router `exec`, and rclone is a plain foreground child). rclone catches the
signal, cleans up, and exits normally with status 130 (143 for SIGTERM). A
child that exits normally tells Bash that it handled the signal, so Bash
keeps running the script:

```text
^C[ERR ] [a] rclone exited with status 130
[INFO] [a] the first bisync run needs --resync (check the paths first)
[INFO] [a] bisync also fails while another bisync ...
[INFO] [b] copy-push /home/u/b → od:b
```

Checked with a real `rclone copy` between two temp directories on a
pseudo-terminal: rclone exited 130 and the parent script continued.

The same happens during the remote check before each pair (`rclone lsf`,
up to about 45 s on a bad network): Ctrl+C there is reported as
`remote 'od' unreachable`, and the next pair runs.

### `kill <holder>` leaves rclone running

A locked pair prints `already syncing (PID <holder>, ...); ... stop it with
'kill <holder>'`. The holder is `sync.sh` (the lock records `$$`), and
rclone is its child:

```text
4242  bash sync.sh docs        ← holds the lock, PID in the hint
└─ 4250  rclone bisync ...     ← inherited the lock's file descriptor
```

Bash cannot run a trap while it waits for a foreground child, and without
a trap SIGTERM kills it at once. rclone gets no signal, keeps syncing as an
orphan, and keeps the lock through the inherited descriptor, so the next
`sync docs` still says "already syncing", now with a dead PID.

### `systemctl stop`

`systemctl --user stop` signals every process of the unit (the default
`KillMode=control-group`), so Bash and rclone both get SIGTERM; Bash dies at
once (checked: the parent exits 143 and never runs its next line). The run
already ends, but `sync` logs nothing. With the trap below and
`KillMode=mixed`, Bash survives, rclone cleans up, and the journal shows
`[WARN] [<pair>] interrupted`.

## Behavior

### `rclone_run` (lib/rclone.sh)

`rclone_run <arg>...` runs rclone under a trap that passes SIGTERM on to
it and returns its exit status:

```bash
( trap - INT QUIT; exec rclone "$@" ) <&0 &
```

- rclone runs as a background child, so Bash can run its trap while it
  waits. A non-interactive Bash makes background children ignore SIGINT;
  `trap - INT QUIT` before `exec` restores the default. `<&0` keeps the
  caller's stdin (Bash gives background children `/dev/null`), so rclone
  can still prompt for a config password. rclone stays in the caller's
  process group, so Ctrl+C reaches it directly as before.
- While it runs, the TERM trap sends SIGTERM to rclone. The INT trap only
  notes the signal: Ctrl+C already reaches rclone from the terminal. `wait`
  returns early when a trapped signal arrives, so the wait repeats until
  rclone has exited, and the status is rclone's own (130/143 when it was
  signalled).
- **A signal must reach rclone once.** When a second one arrives
  microseconds after the first (direct plus forwarded), rclone dies
  before it cleans up: checked with a real `rclone copy` between temp
  directories, 2 of 5 group signals left the `.partial` file and no
  `Signal received` line. For bisync that can leave its lock file. Signals
  a few milliseconds apart are harmless. So SIGINT, which arrives through
  the process group, is never forwarded, and schedule units get
  `KillMode=mixed`: `systemctl stop` sends SIGTERM to the main process only
  (`sync`), which forwards it once; the rest of the unit gets SIGKILL only
  after the stop timeout. With both, 16 of 16 real runs cleaned up.
- `kill -INT <holder>` reaches Bash only and is not forwarded: the run
  continues, as today. A SIGTERM sent to the whole group by hand
  (`kill -- -<pgid>`) still reaches rclone twice; that is not a case
  rclonex suggests.
- The caller's own INT/TERM traps are saved (`trap -p`) before and
  restored after. This is the only `trap` in a library; it is
  function-scoped and leaves the caller's state as it was (`lib/AGENTS.md`
  forbids file-scope traps).

### Schedule units

The schedule service unit (`__unit_schedule_service_content`) gains
`KillMode=mixed` after `SuccessExitStatus=130 143`. Existing units are
rewritten by `schedule restart <pair>` (or `schedule enable`), which
rewrites only changed units (D76); until then a stop works as today. Mount
service units are unchanged: `mount --foreground` `exec`s rclone, so
there is no Bash in between.

### Callers

`rclone_remote_reachable` and the transfer in `__sync_pair` run rclone
through `rclone_run`. `check` and `schedule ready` call
`rclone_remote_reachable` too and get the same forwarding; their handling
of 130/143 is unchanged (out of scope). `rclone listremotes` (local,
instant, captured with `$(...)`) and `mount` (`exec` or `--daemon`) are
unchanged.

### `sync`

In `__sync_pair`, after the remote check and after the transfer:

| rclone status | Meaning | `sync` does |
|---|---|---|
| 0 | done | `[ OK ]` after the transfer, next pair |
| 130 | SIGINT (Ctrl+C) | `[WARN] [<pair>] interrupted`, no error line, no bisync hints; no further pair runs; exit 130 |
| 143 | SIGTERM (`kill`, `systemctl stop`) | Same with exit 143 |
| other | failure | As today: `[ERR ]` (`unreachable` or `rclone exited with status N`), bisync hints, next pair, exit 1 at the end |

- `__sync_pair` returns 130 or 143; `__sync_locked` passes the status on
  after releasing the lock; `main` stops the loop on either and returns it.
- An interrupt wins over earlier failures: pair `a` fails, pair `b` is
  interrupted → exit 130 (or 143).
- Pairs that already finished keep their `[ OK ]` or `[ERR ]` lines; pairs
  that did not start print nothing.
- `kill -INT <holder>` is not forwarded (see above).
- A signal while no rclone runs (loading a pair, taking the lock) is
  handled by Bash as today: the script ends with that signal, and the lock
  is released when the process exits.
- A Ctrl+C at the confirmation prompt is unchanged (`ask_confirm` cancels).
- The "already syncing" hint keeps `kill <holder>`: with the trap, it now
  stops rclone and the run.
- Schedule units already list `SuccessExitStatus=130 143`, so an
  interrupted scheduled run sends no failure notice.

Exit 130/143 is new in the exit code lists: `CLAUDE.md`, `AGENTS.md`,
`cmd/AGENTS.md`, `docs/commands.md`, and `sync` help say "130 or 143 when
interrupted".

## Files

| File | Change |
|---|---|
| `lib/rclone.sh` | New `rclone_run`; `rclone_remote_reachable` uses it |
| `lib/systemd.sh` | `KillMode=mixed` in the schedule service unit |
| `docs/schedule.md` | `KillMode=mixed` in the unit listing; `schedule restart` once to apply it |
| `lib/AGENTS.md` | The function-scoped trap exception for `rclone_run` |
| `cmd/sync.sh` | `rclone_run` for the transfer; statuses 130 and 143 after the remote check and the transfer, in `__sync_locked`, and in the loop in `main` |
| `cmd/help.sh`, `docs/commands.md` | Exit codes; Ctrl+C or `kill` stops every remaining pair |
| `CLAUDE.md`, `AGENTS.md`, `cmd/AGENTS.md` | Exit codes 130/143 for `sync`; `KillMode=mixed` in the Schedules section |
| `docs/specs/README.md` | Row 12c and D85 |
| `tests/mocks/mock`, `tests/AGENTS.md` | Optional `<key>.sleep`: the mock waits that many seconds and exits 130/143 on SIGINT/SIGTERM, recording the signal |
| `tests/test_sync.sh`, `tests/test_rclone.sh`, `tests/test_systemd.sh` | Below |

## Decision

| # | Decision | Status |
|---|---|---|
| D85 | rclone exit 130 (SIGINT) or 143 (SIGTERM), from the transfer or the remote check, means interrupted: `sync` warns, runs no further pair, and exits with that status. `sync` runs rclone under a function-scoped trap (`rclone_run`) that forwards SIGTERM (not SIGINT, which the terminal already delivers) to it, so `kill <holder>` stops rclone too; schedule units use `KillMode=mixed` so rclone gets `systemctl stop`'s SIGTERM once. | Confirmed |

## Tests

Status-based, with `mock_reply`:

- `rclone.copy` 130 on the first of two pairs: exit 130,
  `[WARN] [a] interrupted`, no `[ERR ]`, and no rclone call for `b`.
- The same with 143.
- A failed bisync with 130 prints no bisync hints.
- `rclone.lsf` 130: exit 130, `interrupted`, no `unreachable`, no transfer.
- Exit 1 from rclone still runs the next pair (unchanged).
- `a` fails with 1, then `b` gets 130 (`mock_then`): exit 130.

Signals, with a sleeping mock (`rclone.copy.sleep`), the `sync` started as
its own process group (job control, like `test_runner.sh`):

- SIGTERM to the `sync` process only (`kill <holder>`): the mock records
  TERM, `sync` exits 143 at once, the second pair never runs, the lock is
  free afterwards.
- SIGINT to the group (Ctrl+C): exit 130, the second pair never runs.
- SIGTERM to the group: exit 143, `interrupted` logged (the mock does not
  model rclone's double-signal race; the real runs above cover it).

`tests/test_rclone.sh`: `rclone_run` returns rclone's status, passes the
arguments unchanged, leaves the caller's INT/TERM traps as they were,
returns 143 after a SIGTERM sent to the caller (forwarded), and does not
forward a SIGINT sent to the caller.

`tests/test_systemd.sh`: the schedule service unit ends with
`KillMode=mixed`.
