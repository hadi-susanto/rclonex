# rclonex

rclonex is a small Bash wrapper around [rclone](https://rclone.org) that
manages named **pairs**: a remote path plus a local directory. One pair file
drives either syncing (`push`, `pull`, `bisync`, copy, or move) or mounting,
and a mount pair can run permanently as a systemd user service. Pair files are plain
`KEY=value` data, so the settings live in one place and every command reads
them the same way.

**Requirements:**

- Linux
- Bash 4.4 or newer
- [rclone](https://rclone.org/install/), with at least one remote set up
  through `rclone config`
- FUSE 3 (`fusermount3`, from the `fuse3` package) for mounts
- A systemd user session for services

rclonex is user-only. It never needs `sudo` and installs nothing system-wide.

## Install

Go to the directory where the rclonex clone should live, then run the
installer:

```bash
cd ~/apps
curl -fsSL https://raw.githubusercontent.com/hadi-susanto/rclonex/main/install.sh | bash
```

> **The clone goes into `./rclonex` under your current directory**
> (`~/apps/rclonex` above), not into a hidden system location. rclonex runs
> from that clone, and so do its systemd services, so keep it where it is:
> moving or deleting it breaks the `rclonex` command and every service.
> Choose another location with `--dir DIR` (or `RCLONEX_DIR`).

The installer:

1. Clones the repository into `./rclonex`, over SSH when GitHub accepts your
   SSH key and `github.com` is already in your `known_hosts`, otherwise over
   HTTPS. If `./rclonex` is already an rclonex clone that you own, it
   fast-forwards it instead (`git pull --ff-only`). Any other existing
   `./rclonex` is left alone and the install stops.
2. Links `rclonex` into `~/.local/bin`. An existing file, or a link to
   somewhere else, is replaced only with `--force`.
3. Creates `~/.config/rclonex/pairs.d`. Existing config is never touched.
4. Warns, without failing, when the bin directory is not on `PATH`, or when
   rclone or `fusermount3` is missing.

It never uses `sudo` and never installs packages. It needs `git`, and Bash 4.4
or newer.

Pass options after `bash -s --`:

```bash
curl -fsSL https://raw.githubusercontent.com/hadi-susanto/rclonex/main/install.sh | bash -s -- --dir ~/apps/rclonex --bin-dir ~/bin
```

| Option | Environment | Default |
|---|---|---|
| `--dir DIR` | `RCLONEX_DIR` | `./rclonex` in the current directory |
| `--branch B` | `RCLONEX_BRANCH` | the default branch (fresh clones only) |
| `--bin-dir DIR` | `RCLONEX_BIN_DIR` | `~/.local/bin` |
| `--force` | | replace a file or foreign link at `<bin-dir>/rclonex` |
| `--uninstall` | | remove the link (see below) |

If the bin directory is not on `PATH`, add the line the installer prints to
`~/.bashrc` or `~/.profile`, for example:

```bash
export PATH="$HOME/.local/bin:$PATH"
```

**Update** by running the same one-liner again from the same directory (or
with the same `--dir`), or with `git pull` inside the clone.

**From a clone:** if you prefer to clone it yourself, run `install.sh` inside
the clone. It then uses that clone and never clones or pulls:

```bash
git clone https://github.com/hadi-susanto/rclonex.git ~/apps/rclonex
~/apps/rclonex/install.sh
```

**Uninstall:**

```bash
curl -fsSL https://raw.githubusercontent.com/hadi-susanto/rclonex/main/install.sh | bash -s -- --uninstall
```

This removes the `rclonex` link, but only when it points into an rclonex
clone, and finds the clone through the link. The clone, your pairs, and your
services are kept: the installer prints how to disable each service and the
`rm -r` commands for the clone and the config, so you can remove them
yourself. Disable the services before you delete the clone, since they run
from it.

## Quick start

Set up a remote in rclone first, then define pairs:

```bash
rclone config
rclonex add documents -r onedrive:Documents -l ~/Documents -s bisync
rclonex add photos -r onedrive:Pictures -l ~/Photos -s none
rclonex check
```

Sync the `documents` pair. Its first bisync run needs `--resync`; try it with
`--dry-run` first:

```bash
rclonex sync documents --resync --dry-run
rclonex sync documents --resync
rclonex sync documents
```

Mount the `photos` pair once, or run it as a service that mounts it at login:

```bash
rclonex mount photos
rclonex unmount photos
rclonex service enable photos
```

## Configuration

```
~/.config/rclonex/            # $XDG_CONFIG_HOME/rclonex, or $RCLONEX_CONFIG_DIR
  rclonex.conf                # optional defaults for all pairs
  pairs.d/<pair>.conf         # one file per pair
```

The pair ID is the file name without `.conf`. It uses letters, digits, `_`,
and `-`, and starts with a letter or a digit. Only regular `*.conf` files are
loaded: symlinks, dotfiles, and other suffixes are ignored, so renaming
`photos.conf` to `photos.conf.disabled` disables that pair.

### File format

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
- An unknown key, a duplicate key, or a malformed line is an error, reported
  as `file:line`. Only `RCLONE_ARG` may repeat.

### Keys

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
| `RCLONE_ARG` | no | One extra rclone flag per line, may repeat; edited by hand. See [advanced features](docs/advanced-features.md). |

### Sync pairs and mount pairs

A pair with `SYNC_MODE` is a **sync pair**: `sync` uses it, and `mount` and
`service` refuse it. A pair without `SYNC_MODE` is a **mount pair**: `mount`
and `service` use it, and `sync` refuses it. `MOUNT_*` keys only apply to
mount pairs. To keep an offline copy and a mount of the same remote, define
two pairs with different `LOCAL` directories.

### Naming a mount

`MOUNT_VOL_NAME` gives the mount a name instead of rclone's default
`remote:path`. On Linux only the device name (`--devname`) has an effect: it
is what `df`, `findmnt`, and the mount table show. The volume name
(`--volname`) only works on macOS and Windows. Linux file managers such as
Nemo and Nautilus label a mount by its folder name, so to see "OneDrive"
there, use a `LOCAL` such as `/media/OneDrive`.

### Defaults in `rclonex.conf`

`rclonex.conf` uses the same format and accepts only `FILTER_FROM` and the
`MOUNT_CACHE_*` keys (not `RCLONE_ARG`). A value in a pair file always wins over the default.
Change it with `rclonex edit --global`.

```ini
# ~/.config/rclonex/rclonex.conf
MOUNT_CACHE_MODE="full"
MOUNT_CACHE_MAX_SIZE="5G"
```

## Commands

Every command accepts `-h`/`--help`, and `rclonex help <command>` shows the
same text. Exit codes: `0` success, `1` failure or a declined confirmation,
`2` usage error, unknown pair, or a confirmation needed without a terminal.
`-y`/`--yes` skips confirmations.

### list

```bash
rclonex list
rclonex list --porcelain | cut -f1
```

Shows each pair's remote, local directory, sync mode, whether LOCAL is
mounted (`yes`, `no`, or `stale`, see below), its service state, and how
many `RCLONE_ARG` lines it has (`ARGS`). `--porcelain` prints tab-separated
rows with no header or colors: pair, remote, local, sync mode, mounted,
enabled, active, args count. New columns are only ever appended.

### add

```bash
rclonex add documents
rclonex add documents -r onedrive:Documents -l ~/Documents -s bisync
rclonex add photos --remote onedrive:Pictures --local ~/Photos --sync-mode none
rclonex add photos -r onedrive:Pictures -l ~/Photos --vol-name Photos --cache-mode full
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

### edit

```bash
rclonex edit photos --set MOUNT_VOL_NAME=Photos --unset MOUNT_CACHE_MODE
rclonex edit --global --set MOUNT_CACHE_MAX_SIZE=5G
```

`rclonex edit <pair>` on its own asks for every key with its current value
already typed in: Enter keeps it, editing changes it, and clearing the line
unsets it, so it falls back to `rclonex.conf` or the built-in default. Mount
settings are asked only for mount pairs, and choosing a sync mode removes
them. It lists the changes and asks before saving.

- `--set KEY=VALUE` and `--unset KEY` change keys without prompting, for
  scripts (no terminal needed). `--set KEY=` with an empty value also unsets.
- `-g`/`--global` edits `rclonex.conf` the same two ways. A missing file is
  first created from a template that lists every key, commented out with its
  default, so it changes nothing until you set a value.

The file is replaced only when the result is valid, and comments and the
order of the other lines are kept. `edit` refuses to add `SYNC_MODE` to a
pair that has a service. A running service keeps the old settings until
`rclonex service restart <pair>`; `edit --global` lists every pair whose
service is running.

There is no editor mode: to change comments or edit freely, open the file
(`pairs.d/<pair>.conf` or `rclonex.conf`) in any editor, then run
`rclonex check <pair>`. `check` reports a broken file, and a sync pair that
still has a service.

### remove

```bash
rclonex remove photos -y
```

Deletes the pair file after a confirmation (skipped with `-y`). Files in
LOCAL and on the remote are not touched. It refuses while the pair has a
service or LOCAL is mounted.

### sync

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
not stop the others, and the exit status is 1 when any pair failed. `push`,
`pull`, `move-push`, and `move-pull` show the plan and ask for confirmation
unless `-y` or `--dry-run` is given. `--resync` is only allowed when every pair is `bisync`, and it is
never added for you.

Each pair's full rclone command is logged before it runs, and the plan shows
it too. A pair's `RCLONE_ARG` lines come after rclonex's own arguments.
Arguments after `--` go to rclone unchanged, last, for every listed pair: `-- -v` shows what rclone did, and `-- --force` lets
a `bisync` run past its max-delete check. See
[advanced features](docs/advanced-features.md).

### mount and unmount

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

**Stale mounts.** If rclone stops while something still uses LOCAL (for
example Ctrl+C on `mount --foreground` while a shell is `cd`'d into it, or
rclone crashing), rclone's unmount fails and the mount stays behind with
nothing serving it: any access fails with `Transport endpoint is not
connected`. `list` shows such a pair as `stale` and `check` warns about it.
The next `rclonex mount`, `rclonex unmount`, or service start clears it
(`fusermount3 -u`, then a lazy `-uz` when it is still busy, which is safe
because no rclone process is left to flush writes).

### service

```bash
rclonex service enable photos
rclonex service status
rclonex service status --porcelain
rclonex service restart photos
rclonex service disable photos
```

Runs a mount pair permanently. See [Services](#services).

### check

```bash
rclonex check
rclonex check documents --offline
```

A read-only health check that prints one `OK`, `WARN`, `FAIL`, `SKIP`, or
`INFO` line per check. It covers rclone and its version, `fusermount3`, the
config files, each pair's remote (configured and reachable; `--offline` skips
the network), LOCAL, and `FILTER_FROM`, plus services: the user manager, each
unit, orphan units, sync pairs that still have a service, linger, and the
manager's `PATH` and `RCLONE_CONFIG`. Run it after editing a file by hand.
It exits 1 when any check fails.

## Services

`rclonex service enable <pair>` writes
`~/.config/systemd/user/rclonex-<pair>.service`, then enables and starts it.
The unit holds no rclone flags. It runs `rclonex mount --foreground <pair>`,
so the pair file stays the only source of settings. The unit is
`Type=notify` and restarts on failure every 10 seconds, which also covers a
login before the network is up.

- **After `rclonex edit`,** run `rclonex service restart <pair>` to apply the
  change. A restart unmounts briefly, so rclonex never restarts a service by
  itself.
- **Linger:** without it, user services start only when you log in. To start
  them at boot, run `loginctl enable-linger "$USER"` yourself. `check` and
  `service enable` remind you; rclonex never runs it.
- **Environment:** the service sees the systemd user manager's environment,
  not your shell's. If rclone is installed outside the manager's `PATH` (for
  example in `~/.local/bin`), or you set `RCLONE_CONFIG` in your shell,
  `service enable` and `check` warn. Set them in
  `~/.config/environment.d/*.conf`, then log in again.
- **Logs:** `journalctl --user -u rclonex-<pair>`.
- **Ownership:** rclonex only changes unit files whose first line is
  `# Managed by rclonex`.
- **Moving the clone** breaks the units. Run `rclonex service enable <pair>`
  again from the new location; `check` reports units whose command is
  missing.

## Safety notes

- **`push` and `pull` delete files** on the destination to make it match the
  source, and **`move-push` and `move-pull` delete** each moved file from the
  source. Run with `--dry-run` first and read the plan before you confirm.
- **The first `bisync` run needs `--resync`**, and rclonex never adds it for
  you. After a failed bisync, rclonex suggests it without retrying.
- `LOCAL` may not be `/` or your home directory itself, because a `pull` there
  would delete your files.
- `sync` refuses a LOCAL that is currently a mount point, so it never syncs a
  mount into itself.

## Environment variables

| Variable | Effect |
|---|---|
| `RCLONEX_CONFIG_DIR` | Config directory (default `$XDG_CONFIG_HOME/rclonex`, else `~/.config/rclonex`) |
| `RCLONEX_UNIT_DIR` | Unit directory (default `$XDG_CONFIG_HOME/systemd/user`, else `~/.config/systemd/user`) |
| `RCLONEX_BIN_DIR` | Bin directory for `install.sh` (default `~/.local/bin`) |
| `NO_COLOR` | Any non-empty value disables colors |
| `FORCE_COLOR` | Any value other than `0` forces colors, unless `NO_COLOR` is set |

## License

MIT. See [LICENSE](LICENSE).
