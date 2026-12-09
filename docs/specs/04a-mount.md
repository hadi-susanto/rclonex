# 04a — `feature/mount`

Adds one-off mounts: `lib/fuse.sh`, `rclone_mount_args`, `mount`, `unmount`,
the `list` MOUNTED column, the FUSE checks in `check`, and the rule that sync
pairs and mount pairs are separate (D13).

Before step 4b nothing in rclonex creates a unit, so this step has no
service guards. Step 4b adds them to `mount` and `unmount`.

## Files

| File | Change |
|---|---|
| `lib/fuse.sh` | new (D5) |
| `lib/rclone.sh` | add `rclone_mount_args` |
| `lib/pairs.sh` | add `pair_file_keys` (for the `check` warning below) |
| `cmd/mount.sh`, `cmd/unmount.sh` | new |
| `cmd/list.sh`, `cmd/check.sh`, `cmd/sync.sh` | extend |
| `cmd/main.sh`, `cmd/help.sh` | route and document `mount`, `unmount` |
| `tests/mocks/mock`, `tests/lib/harness.sh` | follow-up replies, PID record, `mountpoint` default (below) |
| `lib/AGENTS.md` | add `fuse.sh` to the cohesion table and the dependency line |
| `CLAUDE.md` | layout (`lib/fuse.sh`), pair kinds (D13), `mount`/`sync` rules |

## Pair kinds (D13)

A pair is either a **sync pair** or a **mount pair**, decided by `SYNC_MODE`:

| `SYNC_MODE` | Kind | `sync` | `mount` |
|---|---|---|---|
| `push`, `pull`, `bisync` | sync pair | allowed | refused (exit 2): `[docs] is a sync pair (SYNC_MODE=bisync); mount pairs have no SYNC_MODE` |
| empty (`add -s none`) | mount pair | refused (exit 2, already in step 3) | allowed |

- `sync` also refuses (that pair fails, exit 1) when `LOCAL` is currently a
  mount point, for example a manual `rclone mount`. Syncing through a mount
  syncs the remote with itself.
- An offline copy and a mount of the same remote need two pairs with
  different `LOCAL` directories.
- `check` warns when a sync pair sets `MOUNT_*` keys in its own file (they
  have no effect). Defaults from `rclonex.conf` do not count.

## `lib/fuse.sh` (D5)

Guard: `__RCLONEX_FUSE_LOADED`. Sources `log.sh`. It owns FUSE tooling and
mount-point state, nothing else, so a future FUSE change stays in one file.

| Function | Behavior |
|---|---|
| `fuse_unmount_bin <result_name>` | Sets `fusermount3`, else `fusermount`. Returns 1 when neither exists. |
| `fuse_is_mounted <dir>` | `mountpoint -q -- "$dir"`. Returns 0 when `dir` is a mount point. |
| `fuse_unmount <dir>` | Runs `<bin> -u "$dir"` without `--` (`dir` is always an absolute path). Returns 1 when no binary is found or the unmount fails. |

New dependency line in `lib/AGENTS.md`:
`color.sh → log.sh → prompt.sh | rclone.sh | pairs.sh | systemd.sh | fuse.sh`.

## `lib/rclone.sh` addition

`rclone_mount_args <config_name> <args_name>`:
`mount REMOTE LOCAL --vfs-cache-mode M --cache-dir D --vfs-cache-max-size S --vfs-cache-max-age A`,
plus `--filter-from F` when `FILTER_FROM` is set. The array never contains
`--daemon`, because the command adds it.

## `lib/pairs.sh` addition

`pair_file_keys <pair> <keys_name>` fills an indexed array with the keys the
pair file itself sets, in `PAIR_KEYS` order. Returns 1 when the file does not parse.

## `cmd/mount.sh`

`mount <pair> [--foreground]`

Validation (exit 2): one pair, it exists and loads, and it is a mount pair
(D13).

Flow:
1. rclone is available, `fuse_unmount_bin` succeeds, and the remote exists.
   Otherwise return 1.
2. Refuse (1) when `LOCAL` is already a mount point.
3. Create `LOCAL` when it is missing (D8). Refuse (1) when it is not empty
   (rclone would fail on it without `--allow-non-empty`).
4. `--foreground`: `exec rclone "${args[@]}"`. The PID is kept, as
   `Type=notify` requires.
5. Background: `rclone "${args[@]}" --daemon`. On Linux rclone already waits
   until the mount is ready before it returns, so there is no extra wait.
   Confirm with `fuse_is_mounted`, then `log_success`. Otherwise log an error
   and return 1.

## `cmd/unmount.sh`

`unmount <pair>`

1. Validation (2): the pair exists and loads. Sync pairs are allowed, so a
   stray manual mount can be cleaned up.
2. If the pair is not mounted: `log_info "[pair] not mounted"`, return 0.
3. `fuse_unmount`. On failure: an error with a hint that files may still be
   open in LOCAL, return 1. Never fall back to a lazy unmount (`-z`).

## Extensions

- **`list`** appends MOUNTED (`yes`/`no`) to the table and to
  `--porcelain` (new columns are only appended).
- **`sync`** refuses a mounted `LOCAL` (D13, above), before the remote checks.
- **`check`** adds, after the rclone line:

  | Check | Result |
  |---|---|
  | `fusermount3`/`fusermount` | OK (names the binary), or FAIL when neither exists |
  | `mountpoint` | OK, or FAIL when missing |
  | Sync pair with its own `MOUNT_*` keys | WARN (D13) |
  | Mounted pair | INFO `docs: mounted at LOCAL`; the `LOCAL` writable check still applies |
  | Mount pair | the step 3 INFO line reads `sync mode: none (mount pair)` |

## Test support

- The mock records its PID in `$MOCK_STATE/<name>.pid` on every call, so a
  test can prove that `mount --foreground` kept its PID.
- **Follow-up replies:** after answering, the mock applies
  `$MOCK_STATE/<key>.then` when it exists. Each line is `<other key>
  <status>` and rewrites that key's status. The helper
  `mock_then <key> <other key> <status>` writes it. Example: `rclone.mount`
  then `mountpoint 0`, and `fusermount3` then `mountpoint 1`.
- `mountpoint` defaults to status 1 (not mounted) in every sandbox. The
  generic default of 0 would make every directory look mounted.

## Tests (`tests/test_fuse.sh`, `test_mount.sh`, `test_unmount.sh`, plus `test_rclone.sh`, `test_list.sh`, `test_check.sh`, `test_sync.sh`)

- `rclone_mount_args`: defaults, `rclonex.conf` defaults, a pair value
  overriding them, `FILTER_FROM` with spaces as one argument, no `--daemon`.
- `fuse_unmount_bin` prefers `fusermount3`, falls back to `fusermount`, and
  fails without either (`mock_missing`).
- `mount a`: argv is `mount REMOTE LOCAL --vfs-cache-mode writes … --daemon`.
- `mount a --foreground`: the mock's recorded PID equals the PID that
  started `rclonex`.
- `mount` refuses a sync pair (2), an already mounted LOCAL (1), a non-empty
  LOCAL (1), a missing remote (1), and missing fusermount (1); creates a
  missing LOCAL; fails when the daemon returns but nothing is mounted.
- `unmount`: not mounted → 0 with no fusermount call. Mounted →
  `fusermount3 -u LOCAL`. Without fusermount3, `fusermount -u LOCAL`. A
  failing unmount returns 1 with the open-files hint and no `-z`.
- `sync` on a pair whose LOCAL is mounted fails that pair and never calls
  `rclone sync`.
- `list` and `list --porcelain` show MOUNTED.
- `check` reports fusermount, mountpoint, the `MOUNT_*` warning on a sync
  pair, and the mounted INFO line.
