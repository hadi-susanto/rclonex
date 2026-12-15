# 12a — `feature/sync-lock`

Adds a per-pair lock to `sync`, so the same pair never syncs twice at once:
two terminals, or a terminal and a scheduled run (12b), can no longer run
rclone on the same pair in parallel (D68).

```text
$ rclonex sync docs
[ERR ] [docs] already syncing (PID 4242, lock /run/user/1000/rclonex/sync-docs.lock); wait for it, or stop it with 'kill 4242'
```

It is the first half of the schedule feature and is useful on its own. It
needs only `flock` from util-linux, which every Linux system has.

## Files

| File | Change |
|---|---|
| `lib/lock.sh` | New: `lock_dir`, `lock_path`, `lock_acquire`, `lock_release` |
| `cmd/sync.sh` | Takes the pair's lock before each pair's checks and releases it after the run; the bisync lock hint |
| `cmd/check.sh` | FAIL when `flock` is missing |
| `cmd/help.sh` | `sync` help: the lock and what to do when a pair is locked |
| `docs/commands.md` | `sync` section: the lock |
| `lib/AGENTS.md` | `lock.sh` in the cohesion table and the dependency order (it depends only on `log.sh`) |
| `CLAUDE.md` | Layout, the `sync` row, the sandbox's `RCLONEX_LOCK_DIR` |
| `tests/lib/harness.sh`, `tests/AGENTS.md` | The sandbox sets `RCLONEX_LOCK_DIR=$SANDBOX/locks` |
| `tests/test_lock.sh`, `tests/test_sync.sh`, `tests/test_check.sh` | Below |

## `lib/lock.sh`

One responsibility: named exclusive locks held for the life of an open file
descriptor.

| Function | Behavior |
|---|---|
| `lock_dir` | Prints `$RCLONEX_LOCK_DIR`; else `$XDG_RUNTIME_DIR/rclonex` when `XDG_RUNTIME_DIR` is set; else `${XDG_STATE_HOME:-$HOME/.local/state}/rclonex/locks` |
| `lock_path <name>` | Prints `<lock_dir>/<name>.lock` |
| `lock_acquire <name> <fd_name> <holder_name>` | Creates the directory (mode 0700) when missing, opens the file for appending, and runs `flock -n` on it. Success: truncates the file, writes `$$`, stores the fd in `fd_name`, returns 0. Held: reads the holder's PID into `holder_name` (empty when unreadable), closes the fd, returns 1. Returns 2, logged, when the directory or file cannot be created or `flock` is missing. |
| `lock_release <fd>` | Closes the fd, which releases the lock. The file stays. |

- The runtime directory (`/run/user/<uid>`) is a tmpfs that the shell and
  the systemd user manager share, and it is emptied at logout. The
  fallback is used when no session set `XDG_RUNTIME_DIR` (for example a
  bare `su` shell).
- The lock belongs to the open fd, not to the file. The kernel releases it
  when every process holding the fd has ended, even after `kill -9`. So a
  leftover file never blocks anything, and rclonex never tells the user to
  delete it: deleting the file of a running sync would let a second run
  lock a new file next to it.
- Every child inherits the fd, so rclone holds the lock too. If `sync` is
  killed while rclone keeps running, the pair stays locked until rclone
  ends, which is correct.

## `sync`

For each pair, before its checks (mount point, remote, LOCAL):

1. `lock_acquire "sync-$pair" fd holder`.
2. Status 1: `[ERR ] [<pair>] already syncing (PID <holder>, lock <path>);
   wait for it, or stop it with 'kill <holder>'`. Without a readable PID:
   `[ERR ] [<pair>] already syncing (lock <path>); wait for it to finish`.
   That pair fails; the other pairs run; the exit status is 1 at the end.
3. Status 2: the pair fails with the logged reason.
4. Run the pair as today, then `lock_release "$fd"`, whether it succeeded
   or not.

- `--dry-run` takes the lock too, so a dry run never reads a tree that a
  real run is changing.
- The confirmation is asked before any lock is taken, as today. Another run
  can start while the user reads the plan; the lock then refuses one of
  the two when it starts.
- The lock is per pair. Two pairs with the same LOCAL are not locked against
  each other; `check` does not look for shared LOCAL directories either.

### Bisync lock hint

rclone's own bisync lock (`~/.cache/rclone/bisync/*.lck`) is a plain file,
separate from rclonex's lock. Another bisync of the same paths holds it,
for example a manual `rclone bisync`, and a crashed or killed run leaves it
behind; bisync then stops with `prior lock file found: <path>`. After a
failed `bisync`, next to today's `--resync` hint, `sync` adds:

```text
[INFO] [docs] bisync also fails while another bisync of these paths holds rclone's lock (for example a manual 'rclone bisync'), or when an interrupted run left it behind (rclone reports 'prior lock file found'); see rclone's --max-lock
```

rclone's output is not captured or parsed, so the hint is shown after every
failed bisync, whatever the cause (Q5). rclonex never deletes rclone's lock
file and never adds `--max-lock`; a pair that wants old locks to expire
sets `RCLONE_ARG=--max-lock=2h`.

## `check`

`OK flock` when it is on `PATH`, else `FAIL flock not found (part of
util-linux); sync cannot lock pairs`, after the fusermount and mountpoint
lines.

## Decisions

| # | Decision | Status |
|---|---|---|
| D68 | `sync` takes a per-pair `flock` lock (`lib/lock.sh`) in `$XDG_RUNTIME_DIR/rclonex`; a locked pair fails with the holder's PID and the lock path; rclonex never suggests deleting the file | Confirmed |

### Questions

| # | Question | Answer | Status |
|---|---|---|---|
| Q1 | Lock directory order | `RCLONEX_LOCK_DIR`, then `$XDG_RUNTIME_DIR/rclonex`, then `${XDG_STATE_HOME:-~/.local/state}/rclonex/locks` | Confirmed |
| Q2 | `flock` missing | A hard requirement: the pair does not run (exit 1, logged), and `check` FAILs; never sync unlocked | Confirmed |
| Q3 | `--dry-run` | Takes the lock too; simpler | Confirmed |
| Q4 | Lock scope | Per pair name. Two pairs sharing a LOCAL may run at the same time; that is rclone's business | Confirmed |
| Q5 | Bisync lock hint | Always shown after a failed bisync, saying bisync fails for several reasons, one being rclone's lock held by another (for example manual) bisync or left by an interrupted run; output is not parsed | Confirmed |
| Q6 | Waiting | No `--wait`: a locked pair fails at once; a scheduled run tries again next time | Confirmed |

## Tests

The harness sets `RCLONEX_LOCK_DIR=$SANDBOX/locks`. `flock` is the real one,
used only on the sandbox's lock directory.

- `test_lock.sh`:
  - acquire writes `$$`, release, then acquire again;
  - a second acquire while a background process holds the lock returns 1
    with the PID in the file;
  - after the holder is killed with `-9`, the left-over file does not block
    a new acquire;
  - different names do not block each other;
  - the directory order (`RCLONEX_LOCK_DIR`, `XDG_RUNTIME_DIR`, state dir)
    and mode 0700 for a new directory;
  - `flock` missing (`mock_missing flock`) and an uncreatable directory
    return 2 with an error.
- `test_sync.sh`:
  - a pair locked by another process fails with the PID and path, and the
    other pairs still run (asserted on the rclone mock log);
  - `--dry-run` takes the lock;
  - the lock is free again after a failed run;
  - `flock` missing: the pair never syncs;
  - the bisync lock hint after a failed bisync, and none after a failed
    copy.
- `test_check.sh`: `OK flock` in the healthy output; `flock` missing fails.
