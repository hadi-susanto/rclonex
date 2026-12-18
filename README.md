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
3. Links the bash completion into
   `~/.local/share/bash-completion/completions`, and prints the line that
   turns on zsh completion (see [Tab completion](docs/completion.md)).
4. Creates `~/.config/rclonex/pairs.d`. Existing config is never touched.
5. Warns, without failing, when the bin directory is not on `PATH`, or when
   rclone, `fusermount3`, or the `bash-completion` package is missing.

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
| `--force` | | replace a file or foreign link at `<bin-dir>/rclonex` or the completion link |
| `--uninstall` | | remove the links (see below) |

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

This removes the `rclonex` link and the bash completion link, but only when
they point into an rclonex clone, and finds the clone through the link. The clone, your pairs, and your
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
`--dry-run` first. Then let it sync every 15 minutes:

```bash
rclonex sync documents --resync --dry-run
rclonex sync documents --resync
rclonex sync documents
rclonex schedule enable documents --schedule 15m
```

Mount the `photos` pair once, or run it as a service that mounts it at login:

```bash
rclonex mount photos
rclonex unmount photos
rclonex service enable photos
```

## Documentation

| Page | Covers |
|---|---|
| [Configuration](docs/configuration.md) | Pair files, their keys, sync pairs and mount pairs, `rclonex.conf` defaults, environment variables |
| [Commands](docs/commands.md) | Every command and its options: `list`, `add`, `edit`, `remove`, `sync`, `mount`, `unmount`, `service`, `schedule`, `check`, `log` |
| [Services](docs/services.md) | Running a mount pair permanently as a systemd user service |
| [Schedules](docs/schedule.md) | Syncing a sync pair on a timer (systemd user timers), `SCHEDULE` values, failures |
| [Advanced features](docs/advanced-features.md) | Passing rclone flags with `--` and `RCLONE_ARG` |
| [Tab completion](docs/completion.md) | Completing commands, options, and pairs in bash and zsh |

Every command also accepts `-h`/`--help`, and `rclonex help <command>` shows
the same text.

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

## License

MIT. See [LICENSE](LICENSE).
