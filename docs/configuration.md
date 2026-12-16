# Configuration

rclonex reads one file per pair, plus an optional file of defaults:

```
~/.config/rclonex/            # $XDG_CONFIG_HOME/rclonex, or $RCLONEX_CONFIG_DIR
  rclonex.conf                # optional defaults for all pairs
  pairs.d/<pair>.conf         # one file per pair
```

The pair ID is the file name without `.conf`. It uses letters, digits, `_`,
and `-`, and starts with a letter or a digit. Only regular `*.conf` files are
loaded: symlinks, dotfiles, and other suffixes are ignored, so renaming
`photos.conf` to `photos.conf.disabled` disables that pair.

Create and change pair files with [`add`](commands.md#add) and
[`edit`](commands.md#edit), or by hand followed by
[`check`](commands.md#check).

## File format

```ini
# ~/.config/rclonex/pairs.d/documents.conf
REMOTE="onedrive:Documents"
LOCAL="~/Documents"
SYNC_MODE="bisync"
```

- One `KEY=value`, `KEY="value"`, or `KEY='value'` per line. Blank lines and
  full-line `#` comments are allowed.
- Files are read as data, never run as shell code. There is no escape
  processing and no variable expansion, except that a leading `~/` or
  `$HOME/` in a path becomes your home directory.
- A key the file does not allow (the error lists the ones it does), a
  duplicate key, or a malformed line is an error, reported as `file:line`.
  Only `RCLONE_ARG` may repeat.

## Keys

| Key | Required | Meaning |
|---|---|---|
| `REMOTE` | yes | `remote:path`; the remote must exist in `rclone listremotes` |
| `LOCAL` | yes | Absolute local directory (the sync side or the mount point). Not `/` and not your home directory itself. |
| `SYNC_MODE` | sync pairs | `push`, `pull`, `bisync`, `copy-push`, `copy-pull`, `move-push`, or `move-pull`. Leave it out for a mount pair. |
| `FILTER_FROM` | no | rclone filter file, passed as `--filter-from` to sync and mount |
| `MOUNT_VOL_NAME` | no | Name of the mount, passed as `--volname` and `--devname` (see below) |
| `MOUNT_CACHE_MODE` | no | `off`, `minimal`, `writes`, or `full` (default `writes`) |
| `MOUNT_CACHE_DIR` | no | Default `~/.cache/rclone` |
| `MOUNT_CACHE_MAX_SIZE` | no | Default `1G` (rclone size syntax) |
| `MOUNT_CACHE_MAX_AGE` | no | Default `720h` (rclone duration syntax) |
| `SCHEDULE` | no | Sync pairs: when `rclonex schedule enable` syncs it: `15m`, `1h`, `1d`, or a calendar expression such as `Mon..Fri 09:00`. See [Schedules](schedule.md#schedule-values). |
| `SCHEDULE_AC_POWER` | no | Sync pairs: `true` skips scheduled runs on battery (default `false`) |
| `SCHEDULE_RANDOM_DELAY` | no | Sync pairs: random delay before each scheduled run, such as `30s`, `5m`, or `1h`; `0` for none |
| `RCLONE_ARG` | no | One extra rclone flag per line, may repeat; edited by hand. See [advanced features](advanced-features.md#extra-flags-on-every-run-rclone_arg). |

## Sync pairs and mount pairs

A pair with `SYNC_MODE` is a **sync pair**: `sync` uses it, and `mount` and
`service` refuse it. A pair without `SYNC_MODE` is a **mount pair**: `mount`
and `service` use it, and `sync` refuses it. `MOUNT_*` keys only apply to
mount pairs, and `SCHEDULE*` keys only to sync pairs. To keep an offline copy and a mount of the same remote, define
two pairs with different `LOCAL` directories.

## Naming a mount

`MOUNT_VOL_NAME` gives the mount a name instead of rclone's default
`remote:path`. On Linux only the device name (`--devname`) has an effect: it
is what `df`, `findmnt`, and the mount table show. The volume name
(`--volname`) only works on macOS and Windows. Linux file managers such as
Nemo and Nautilus label a mount by its folder name, so to see "OneDrive"
there, use a `LOCAL` such as `/media/OneDrive`.

## Defaults in `rclonex.conf`

`rclonex.conf` uses the same format and accepts only `FILTER_FROM`,
`SCHEDULE_AC_POWER`, `SCHEDULE_RANDOM_DELAY`, and the `MOUNT_CACHE_*` keys
(not `RCLONE_ARG` or `SCHEDULE`). A value in a pair file always wins over
the default. Change it with `rclonex edit --global`.

```ini
# ~/.config/rclonex/rclonex.conf
MOUNT_CACHE_MODE="full"
MOUNT_CACHE_MAX_SIZE="5G"
SCHEDULE_AC_POWER="true"
SCHEDULE_RANDOM_DELAY="5m"
```

A schedule's units hold its `SCHEDULE_*` values, so after you change one
here, run `rclonex schedule restart <pair>` for each schedule (`edit
--global` lists them). A pair opts out with its own `SCHEDULE_AC_POWER=false`
or `SCHEDULE_RANDOM_DELAY=0`.

## Environment variables

| Variable | Effect |
|---|---|
| `RCLONEX_CONFIG_DIR` | Config directory (default `$XDG_CONFIG_HOME/rclonex`, else `~/.config/rclonex`) |
| `RCLONEX_UNIT_DIR` | Unit directory (default `$XDG_CONFIG_HOME/systemd/user`, else `~/.config/systemd/user`) |
| `RCLONEX_LOCK_DIR` | Lock directory for `sync` (default `$XDG_RUNTIME_DIR/rclonex`, else `~/.local/state/rclonex/locks`) |
| `RCLONEX_BIN_DIR` | Bin directory for `install.sh` (default `~/.local/bin`) |
| `NO_COLOR` | Any non-empty value disables colors |
| `FORCE_COLOR` | Any value other than `0` forces colors, unless `NO_COLOR` is set |
