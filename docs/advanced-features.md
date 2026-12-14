# Advanced features

These features are for users who know rclone. rclonex passes the arguments
on without checking them; rclone reports a flag it does not accept.

## Passing rclone flags with `--`

Every argument after `--` goes to rclone unchanged, for this run only:

```bash
rclonex sync documents -- -v                    # show what rclone did
rclonex sync documents -- -P                    # live progress
rclonex sync notes -- --force                   # bisync past its max-delete check
rclonex sync documents notes -- --bwlimit 2M    # every listed pair gets the flags
rclonex mount photos -- --vfs-cache-mode=full   # override MOUNT_CACHE_MODE once
```

rclone prints nothing on a successful run unless it gets `-v`, and `bisync`
stops when too many files were deleted unless it gets `--force`. Both are
one-off choices, which is what `--` is for.

- **Where they go.** The pair is given before `--`. Anything after it is
  never read as a pair or as a rclonex option. A flag and its value may be
  separate (`--bwlimit 2M`) or joined (`--bwlimit=2M`).
- **Which command gets them.** A sync pair passes them to its `sync`,
  `bisync`, `copy`, or `move` command (see the mode table in the README).
  A mount pair passes them to `rclone mount`.
- **Order.** They come after every argument rclonex builds. rclone uses the
  last value of a flag that takes one, so `-- --vfs-cache-mode=full`
  overrides the pair's `MOUNT_CACHE_MODE` for that mount.
- **Several pairs.** `rclonex sync a b -- <flags>` passes the same flags to
  each pair. A flag that only one command has, such as `bisync`'s `--force`,
  fails the pairs whose command does not accept it; the other pairs still
  run.
- **rclonex's own options.** Use rclonex's `--dry-run` and `--resync`, not
  rclone's: only rclonex's `--dry-run` skips the confirmation, and only its
  `--resync` is checked against the pair's mode. Flags after `--` never skip
  the confirmation. `mount` refuses `--daemon`, because rclonex already runs
  rclone in the background unless `--foreground` is given.
- **Services.** A service runs `rclonex mount --foreground <pair>` and gets
  no flags from the command line.

### The logged command

Before rclone runs, rclonex logs the direction, then the full command with
each argument quoted for the shell, so you can see what runs and copy it to
try by hand:

```text
[INFO] [documents] bisync /home/me/Documents ↔ onedrive:Documents
[INFO] [documents] rclone bisync /home/me/Documents onedrive:Documents -v
```

The confirmation plan of `sync` shows the same command under each pair, so
the flags are visible before you answer.

> **Never pass passwords, keys, or tokens this way** (for example
> `--s3-secret-access-key`, `--webdav-pass`, or an inline
> `:backend,pass=...:` remote). The command is logged to the terminal, and
> to the journal for a service, and anyone on the machine can see it in `ps`
> while rclone runs. Store credentials with `rclone config`, which keeps them
> out of the command line.
