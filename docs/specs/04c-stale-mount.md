# 04c — `fix/stale-mount`

Detects and cleans up **stale** FUSE mounts: a mount whose rclone process is
gone while the kernel still lists the mount point. Every access to it fails
with `Transport endpoint is not connected` (ENOTCONN).

How one appears: `rclonex mount <pair> --foreground`, then Ctrl+C while a
shell, file manager, or open file still uses LOCAL. rclone's unmount fails
with `Device or resource busy`, rclone exits anyway, and the mount stays
behind. A crashed rclone (also under a service) leaves the same state.

Before this step `fuse_is_mounted` used only `mountpoint -q`, which has to
stat the directory, fails with ENOTCONN, and so reports "not mounted":
`mount` then failed in `mkdir` (`Cannot create mount point`) and `unmount`
said `not mounted`.

`mount --foreground` ends in `exec rclone`, so rclonex cannot react to a
failed unmount on Ctrl+C. Instead of preventing a stale mount, the next
`mount` or `unmount` recovers from it (D36).

## Files

| File | Change |
|---|---|
| `lib/fuse.sh` | add `fuse_mount_state`, `fuse_clear_stale`; `fuse_is_mounted` also counts stale mounts |
| `cmd/mount.sh`, `cmd/service.sh` | clear a stale LOCAL before mounting (D34) |
| `cmd/unmount.sh` | clear a stale LOCAL (D35) |
| `cmd/list.sh`, `cmd/check.sh` | show `stale` / warn (D35) |
| `cmd/help.sh`, `README.md`, `CLAUDE.md` | document the behavior |
| `tests/lib/harness.sh` | `RCLONEX_MOUNTINFO_FILE` default and `mock_stale_mount` |

## `lib/fuse.sh` (D33)

`fuse_mount_state <dir> <result_name>` sets the result to:

| State | When |
|---|---|
| `mounted` | `mountpoint -q -- <dir>` succeeds |
| `stale` | it fails, but `<dir>` is a mount point in the mount table |
| `none` | otherwise |

The mount table is `${RCLONEX_MOUNTINFO_FILE:-/proc/self/mountinfo}`; tests
point it at a sandbox file. A line matches when its fifth field (the mount
point) equals `<dir>` with trailing slashes removed, its parent resolved with
`readlink -f` (the parent is never on the stale mount, the directory itself
cannot be stat'ed), and the kernel's octal escapes applied (`\` → `\134`,
space → `\040`, tab → `\011`, newline → `\012`).

`fuse_is_mounted <dir>` succeeds for `mounted` and `stale`, so every caller
that only asks "is something mounted here" (`sync`, `remove`, `check`'s
INFO line, `service enable`'s manual-mount guard) treats a stale mount as a
mount without changes.

`fuse_clear_stale <dir>` runs `<bin> -u <dir>`, and when that fails (still
busy) `<bin> -uz <dir>`. It logs
`Cleared a stale mount at <dir> (rclone was no longer running)` and returns 1
(logged) when both fail. A lazy unmount stays forbidden for live mounts,
where it could hide unflushed writes; a stale mount has no rclone process
left, so nothing is waiting to be written (D34).

## Commands

| Command | `mounted` | `stale` |
|---|---|---|
| `mount` (also `--foreground`, the service's `ExecStart`) | refused, as before | `fuse_clear_stale`, then mount as usual (D34) |
| `service enable` | manual-mount guard, as before | `fuse_clear_stale`, then prepare LOCAL and enable (D34) |
| `unmount` | `fusermount3 -u`, as before | `fuse_clear_stale`, `[ OK ] [pair] cleared a stale mount at LOCAL` (D35) |
| `list` | MOUNTED `yes` | MOUNTED `stale` (porcelain too) (D35) |
| `check` | INFO `mounted at` | WARN `<pair>: stale mount at LOCAL (rclone is no longer running; run 'rclonex unmount <pair>')` (D35) |
| `sync` | refused | refused (it is a mount point) |
| `remove` | refused | refused (run `rclonex unmount` first) |

`mount`'s check after `rclone --daemon` requires `mounted`, not just
`fuse_is_mounted`. The active-service guards in `mount` and `unmount` still
come first.

`mount`'s help and the README say that Ctrl+C can leave a stale mount when
something still uses LOCAL, and that the next `mount` or `unmount` cleans it
(D36).

## Tests

- `test_fuse.sh`: the three states, the mountinfo match (trailing slash,
  escaped space, a symlinked parent, a longer path that only shares a
  prefix), `fuse_clear_stale` with `-u` succeeding, with `-u` failing and
  `-uz` succeeding, and with both failing.
- `test_mount.sh`: a stale LOCAL is cleared, then mounted (background and
  `--foreground`); a failed clear exits 1 without `rclone mount`.
- `test_service.sh`: `enable` clears a stale LOCAL.
- `test_unmount.sh`: a stale LOCAL is cleared with the `-u` then `-uz` calls.
- `test_list.sh`, `test_check.sh`: `stale` and the WARN line.
- `test_sync.sh`, `test_remove.sh`: a stale LOCAL is refused.
