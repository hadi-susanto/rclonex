# Advanced features

These features are for users who know rclone. rclonex passes the arguments
on without checking which flags they are (only that an `RCLONE_ARG` line is a
flag); rclone reports a flag it does not accept.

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
  `bisync`, `copy`, or `move` command (see the
  [mode table](commands.md#sync)).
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
  no flags from the command line. Give a service extra flags with
  [`RCLONE_ARG`](#extra-flags-on-every-run-rclone_arg) in its pair file.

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

## Extra flags on every run: `RCLONE_ARG`

`--` is for one run. For flags a pair should get every time, and for the
only way to give a service extra flags, add `RCLONE_ARG` lines to the pair
file by hand, one argument per line:

```ini
# ~/.config/rclonex/pairs.d/inbox.conf
REMOTE="onedrive:Inbox"
LOCAL="~/Inbox"
SYNC_MODE="move-push"
RCLONE_ARG=--delete-empty-src-dirs
RCLONE_ARG=--bwlimit=2M
RCLONE_ARG=--fast-list
RCLONE_ARG="--backup-dir=onedrive:Old Inbox"
```

- **Format.** Each line becomes exactly one argument: nothing is split,
  globbed, or expanded, and quotes keep a value with spaces together.
  Write a flag and its value on one line as `--flag=value`; a line that
  does not start with `-` (such as `2M` on its own line) makes the pair
  invalid with a `file:line` error. Values are literal: `~` is not
  expanded, unlike path keys.
- **Hand-edited only.** `add` and `edit` never write `RCLONE_ARG`, and
  `edit --set`/`--unset RCLONE_ARG` is refused. Every other edit keeps the
  lines and their order. Interactive `edit` lists them before its prompts.
  `rclonex.conf` refuses them: they are per pair.
- **Which command gets them.** A sync pair passes them to its `sync`,
  `bisync`, `copy`, or `move` command; a mount pair to `rclone mount`,
  including its service. rclone reports a flag the command does not
  accept. After adding or removing `SYNC_MODE`, `edit` warns that the
  lines must fit the new command.
- **Order.** They come after rclonex's own flags and before the arguments
  after `--`:

  ```text
  rclone sync LOCAL REMOTE [rclonex flags] RCLONE_ARG... ARGS_AFTER_--...
  rclone mount REMOTE LOCAL [rclonex flags] RCLONE_ARG... ARGS_AFTER_--... [--daemon]
  ```

  So `RCLONE_ARG=--vfs-cache-mode=full` overrides `MOUNT_CACHE_MODE`. Do not
  add `--dry-run` or `--resync` this way; use rclonex's options.
- **The same flag in both places.** Both are passed, and rclone decides by
  the kind of flag:

  | Flag kind | Example | Result |
  |---|---|---|
  | One value | file `--bwlimit=2M`, `-- --bwlimit=10M` | the last wins: the command line, for that run |
  | Repeatable | file `--exclude=*.tmp`, `-- --exclude=*.bak` | both apply |
  | Boolean | file `--fast-list` | `-- --fast-list=false` turns it off for one run |
  | Counter | file `-v`, `-- -v` | they add up to `-vv` (debug output) |

- **Never `--daemon` in a mount pair.** Its service runs
  `mount --foreground`, which execs rclone; with `--daemon` rclone forks and
  its main process exits, so the service fails and keeps restarting.
- **Keep one-off overrides out.** Don't make bisync's `--force` permanent:
  every run would skip its max-delete check. Pass it with `--` when needed.
- **Where to see them.** `rclonex list` shows how many a pair has (`ARGS`),
  `rclonex check <pair>` prints the count, and every run logs the full
  command.

> **Never put passwords, keys, or tokens in `RCLONE_ARG`** (for example
> `--s3-secret-access-key`, `--webdav-pass`, or an inline
> `:backend,pass=...:` remote). The full command is logged to the terminal
> and, for a service, to its journal, and is visible in `ps` while rclone
> runs. Store credentials with `rclone config`.

For a service or a schedule, `RCLONE_ARG="--verbose"` is recommended: rclone
then logs what it transfers to the journal, where `rclonex log <pair>`
shows it. Without it a successful run logs only rclonex's own lines.

After editing the lines:

- a mount pair with a service: `rclonex check <pair>`, then
  `rclonex service restart <pair>`; if it fails, read
  `rclonex log <pair> --last` for the logged command and rclone's error;
- a sync pair: try `rclonex sync <pair> --dry-run` first.
