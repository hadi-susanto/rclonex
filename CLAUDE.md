# CLAUDE.md

rclonex is a pure-Bash wrapper around `rclone` that manages named **pairs**
(a remote path plus a local directory). One pair definition drives syncing
(`sync`), scheduled syncs as systemd user timers (`schedule`), one-off mounts
(`mount`), and permanent mounts as systemd user services (`service`). There is no build step. Tests are plain Bash under
`tests/` and run with `tests/run.sh`.

## Doc Map

Read the matching `AGENTS.md` before editing a script. Their rules are binding.

| File | Scope |
|---|---|
| `AGENTS.md` | Global Bash rules: strict mode, `main()` structure, guard clauses, blank line before `return`/`exit`, function docs, `1`/`0` booleans, safety, validation |
| `cmd/AGENTS.md` | `rclonex` router and `cmd/*.sh`: `__parse_args` → help → `__validate_options` → `main`, `CMD` sub-actions, `exec bash` routing, confirmation, exit codes 0/1/2 (130/143 interrupted), sub-commands (`cmd/<command>/<action>.sh`), command parts |
| `lib/AGENTS.md` | `lib/*.sh`: sourced only, no strict mode, `__RCLONEX_*_LOADED` guard, dependency order, one responsibility per library, prompts only in `prompt.sh`, no `exit`, results through namerefs |
| `tests/AGENTS.md` | Test suite: runner, sandbox, mocks, asserts, one file per area, Ctrl+C handling |
| `README.md` | User docs landing page: requirements, install, quick start, links to `docs/`, safety notes |
| `docs/configuration.md` | User docs: config directory, pair file format and keys, pair kinds, `rclonex.conf`, environment variables |
| `docs/commands.md` | User docs: every command, its options, and exit codes |
| `docs/services.md` | User docs: mount pairs as systemd user services |
| `docs/schedule.md` | User docs: sync pairs on systemd user timers, `SCHEDULE` values, calendar primer |
| `docs/advanced-features.md` | User docs for advanced use: passing rclone flags with `--` and `RCLONE_ARG` |
| `docs/completion.md` | User docs: bash and zsh Tab completion, setup, what is completed |
| `docs/specs/` | Per-branch implementation specs and open decisions (D1–D101) |

Status: new project. This file is the design spec until the code exists. Once a
part is implemented the source is authoritative: update this file and the
user docs (`README.md`, `docs/*.md`) whenever behavior changes. Out of scope
for now: integration with SysKit or Mint Provisioner (no modules, no shared
libs, no registry files).

## Safety

The general rules are in `AGENTS.md`. Specific to this project:

- rclonex is user-only: no global install and no system units.
- Validate with `tests/run.sh`. Every test runs in a sandbox: a temp `HOME`
  with `XDG_*` unset, `RCLONEX_CONFIG_DIR`/`RCLONEX_UNIT_DIR`/
  `RCLONEX_LOCK_DIR` inside it, and
  mock `rclone`, `systemctl`, `fusermount3`, `fusermount`, `loginctl`,
  `mountpoint`, `systemd-analyze`, `notify-send`, and `journalctl` first
  on `PATH`.

## Layout

```
rclonex                  # entrypoint: resolve root, export, exec cmd/main.sh
install.sh               # bootstrap: clone from GitHub, link into ~/.local/bin
README.md                # user docs landing page: install, quick start, links
docs/*.md                # user docs: configuration, commands, services, advanced
docs/specs/              # per-branch implementation specs
cmd/main.sh              # __parse_args + explicit case dispatch
cmd/help.sh
cmd/list.sh              # pairs + mount/service state
cmd/add.sh  remove.sh  edit.sh   # manage pairs.d and rclonex.conf
cmd/edit/interactive.sh  # part of edit.sh: the interactive edit
cmd/sync.sh              # push | pull | bisync | copy-* | move-*
cmd/mount.sh  unmount.sh # foreground/background mount of a pair
cmd/service.sh           # router: enable | disable | status | restart <pair>
cmd/service/<action>.sh  # one sub-command per action (enable, disable, ...)
cmd/schedule.sh          # router: enable | disable | status | restart | ready | notify
cmd/schedule/<action>.sh # one sub-command per action
cmd/check.sh             # doctor: rclone, fuse, remotes, linger, stale units
cmd/log.sh               # journalctl --user for a pair's units
cmd/complete.sh          # hidden `__complete`: Tab completion candidates
completion/rclonex.bash  # bash shim (linked by install.sh)
completion/_rclonex      # zsh shim (fpath)
lib/log.sh  lib/color.sh
lib/prompt.sh            # console prompts (read): ask_text, ask_confirm, ask_choice
lib/rclone.sh            # detection, version, remote existence/reachability
lib/pairs.sh             # discover/parse/validate pairs.d and rclonex.conf
lib/systemd.sh           # unit write/remove/state, daemon-reload
lib/fuse.sh              # fusermount3/fusermount, mount state (mounted/stale/none), unmount
lib/lock.sh              # per-name flock locks (sync's per-pair lock)
lib/schedule.sh          # SCHEDULE values: intervals, calendar expressions, next runs
tests/run.sh             # test runner: tests/run.sh [file...]
tests/lib/harness.sh     # sandbox, asserts, mock helpers (sourced by tests)
tests/mocks/mock         # generic mock linked as rclone, systemctl, ...
tests/test_<area>.sh     # one file per area
tests/fixtures/          # fixture test files for the runner's own tests
.github/workflows/ci.yml # shellcheck + tests on every push and PR
```

### Entrypoint and dispatch

- `rclonex` has no `.sh` suffix because it is the file linked onto `PATH`. It
  is called through a symlink, so it resolves its real location with
  `readlink -f "${BASH_SOURCE[0]}"`. It exports `RCLONEX_ROOT`, `RCLONEX_CMD`
  (`$RCLONEX_ROOT/cmd`), and `RCLONEX_LIB` (`$RCLONEX_ROOT/lib`), then runs
  `exec bash "$RCLONEX_CMD/main.sh" "$@"`. Its only other logic is an inline
  top-level guard that refuses Bash older than 4.4 (D19, D24): before 4.4,
  `"${arr[@]}"` of an empty array is unbound under `set -u`.
- `cmd/main.sh`: `__parse_args` stores the command in `options[CMD]` and
  defaults to `help`. A leading option other than `-h`/`--help` is an error.
  It passes the remaining arguments through unchanged. The `case` statement
  `exec`s `bash "$RCLONEX_CMD/<command>.sh"`, and paths are never built from
  user input. The hidden `__complete` routes to `cmd/complete.sh` and is
  not in `help`. These help forms all work: `help <cmd>`, `<cmd> help`,
  `<cmd> -h`, `<cmd> --help`.
- Each `cmd/*.sh` is an executable-style script with its own `__parse_args`
  and `main`. Scripts source what they need from `$RCLONEX_LIB`.

### Commands

| Command | Behavior |
|---|---|
| `list [--porcelain]` | Table of pair, remote, local, sync mode, mounted?, service enabled/active, and the `RCLONE_ARG` count (`ARGS`, D64). `--porcelain` prints tab-separated rows to stdout with no colors; new columns are only appended. |
| `add <pair> [-r R] [-l L] [-s M] [-f F] [mount flags]` | Writes `pairs.d/<pair>.conf` (`--remote`, `--local`, `--sync-mode push\|pull\|bisync\|copy-push\|copy-pull\|move-push\|move-pull\|none`, `--filter-from`). Mount flags `--vol-name`, `--cache-mode`, `--cache-dir`, `--cache-max-size`, `--cache-max-age` set the `MOUNT_*` keys; they are refused with a sync mode and make a mount pair without `-s` (D40). Prompts for missing values on a TTY, otherwise exits 2; a mount pair added on a TTY without mount flags gets an optional "Customize mount settings?" round, where an empty answer leaves the key unset (D41). Never overwrites an existing file. |
| `remove <pair>` | Deletes the pair file. Refuses while the pair is mounted or has a unit (tell the user to run `service disable` first). Asks for confirmation unless `-y`. |
| `edit <pair>\|-g\|--global [--set K=V... --unset K...]` | Interactive by default (D42): asks for every key with the current value prefilled (Enter keeps, clearing unsets), mount keys only for mount pairs (a sync mode removes them), shows the changes, and asks before saving. `--set KEY=VALUE`/`--unset KEY` change keys without a TTY (`--set KEY=` also unsets). There is no editor mode (D47): hand edits are checked with `check`. Changes are applied line by line to a temp copy (comments kept, D43), which replaces the file only when it validates. `-g`/`--global` edits `rclonex.conf` the same ways, first creating a missing file from a commented template that sets nothing (D44). Warns that an active service needs `service restart` (`--global` lists every active one, D45), and refuses to add `SYNC_MODE` to a pair that has a unit. |
| `sync <pair>... [--dry-run] [--resync] [-y] [-- <rclone args>...]` | Checks that each remote exists and is reachable first (a failure fails only that pair). `--resync` on a pair that is not `bisync` exits 2. After a failed `bisync` without `--resync` it prints a hint, never adds the flag. `push` = `rclone sync LOCAL REMOTE`, `pull` = `rclone sync REMOTE LOCAL`, `bisync` = `rclone bisync LOCAL REMOTE`, `copy-push`/`move-push` = `rclone copy`/`move LOCAL REMOTE`, `copy-pull`/`move-pull` = `rclone copy`/`move REMOTE LOCAL` (plain, D48, D49). `push`/`pull` delete files on the destination and `move-*` on the source, so they show the plan and ask for confirmation unless `-y` or `--dry-run` (D51). The mode table is `pair_sync_mode_info` in `lib/pairs.sh` (D52). `--resync` is passed only when the user gives it, never added automatically. Arguments after `--` go to every pair's rclone command unchanged, last, and do not change the confirmation (D53, D54). Logs each pair's full `%q`-quoted rclone command, and the plan shows it (D56). Each pair runs under a `flock` lock in `lib/lock.sh` (`$RCLONEX_LOCK_DIR`, else `$XDG_RUNTIME_DIR/rclonex`, else `${XDG_STATE_HOME:-~/.local/state}/rclonex/locks`), `--dry-run` included: a pair another sync holds fails at once with the holder's PID and the lock path, and the file is never deleted (it holds no lock by itself). `flock` is required. After a failed `bisync` it also says rclone's own bisync lock may be held or stale (D68). rclone runs through `rclone_run` (`lib/rclone.sh`), which passes SIGTERM on to it (not SIGINT, which the terminal already delivers); status 130/143 from the remote check or the transfer stops every remaining pair and is the exit status (D85). |
| `mount <pair> [--foreground] [-- <rclone args>...]` | Mount pairs only. Creates a missing LOCAL and refuses a non-empty one. Without `--foreground`, uses rclone `--daemon`. Refuses while the pair's service is active or LOCAL is already a mount point. With `--foreground`, finishes with `exec rclone mount ...` so the process keeps its PID (required for `Type=notify`). Arguments after `--` go to `rclone mount` unchanged, before `--daemon`; `--daemon` among them exits 2 (D55). Logs the full rclone command in both modes (D56). |
| `unmount <pair>` | `fusermount3 -u` (falls back to `fusermount -u`) on LOCAL. Refuses if the pair's service owns the mount (points to `service disable`/`restart`). Clears a stale mount (below). |
| `service enable\|disable\|status\|restart [<pair>]` | Manages `rclonex-<pair>.service` (see below). `status` without a pair lists all rclonex units; `status --porcelain` prints tab-separated rows. |
| `schedule enable\|disable\|status\|restart [<pair>]` | Runs a sync pair on a timer (see Schedules below). `enable [--schedule S] [--on-ac-power] [--random-delay D] [-y]` saves the options in the pair file, shows the plan, asks unless `-y`. `ready <pair>` and `notify <unit>` are used only by the units. |
| `log <pair> [-n N\|all] [-f] [--since T] [--last] [-- <journalctl args>...]` | `exec journalctl --user -u rclonex-<pair>.service -u rclonex-<pair>.timer -n 100` (D86, D87). Needs only a valid pair ID, no pair file or unit (an INFO line when neither exists). Spaced option forms only; no `--until` (D90). `--last` runs `unit_last_invocation` (the newest invocation ID in the unit's last 20 entries, D88) and queries `_SYSTEMD_INVOCATION_ID=<id> + USER_INVOCATION_ID=<id>`; no entries → INFO, exit 0; no ID → WARN and the plain query. `unit_journal_hint` and the `schedule notify` body point to `rclonex log <pair> --last` (D91). Manual runs are not covered (D89). |
| `check [<pair>] [--offline]` | One `OK`/`WARN`/`FAIL`/`SKIP`/`INFO` line per check on stdout, summary on stderr: rclone present and version, fusermount, `flock`, pair files parse, remotes exist (`rclone listremotes`), remotes reachable (skipped with `--offline`), LOCAL usable, unit `ExecStart` path exists, orphan units without a pair, sync pairs that have a unit (D47), linger state (`loginctl show-user`). Exit 1 on any FAIL. Read-only. |

Exit codes: 0 = success, 1 = failure, 2 = usage error or a confirmation that
is needed with no TTY and no `-y`; `sync` exits 130/143 when interrupted
(D85). Every command accepts `-h`/`--help`.

## Completion

Spec: `docs/specs/14-completion.md` (D92–D101). User docs:
`docs/completion.md`.

- `rclonex __complete <words>...` gets the words after `rclonex` up to the
  one being completed and prints its candidates, one per line, or a single
  `@files`/`@dirs` line for the shell's own path completion. Candidates
  ending in `=` or `:` get no trailing space. It always exits 0, silences
  stderr, and reads only files (pairs.d, `rclonex.conf`, the unit dir);
  only `add --remote` runs `rclone listremotes`.
- Pairs depend on the command: sync pairs (`sync`, `schedule enable`),
  mount pairs (`mount`, `unmount`, `service enable`), unit owners with
  orphans (other `service`/`schedule` actions), every pair (`edit`,
  `remove`, `check`; `log` adds unit-only names), nothing for `add`. Only
  long options are offered, once each except `edit --set`/`--unset`. The
  option tables in `cmd/complete.sh` must match each command's help
  (`tests/test_complete.sh` checks it); a new option goes in both.
- `completion/rclonex.bash` and `completion/_rclonex` only call
  `__complete`, always on the `rclonex` found on `PATH`, never the typed
  word (Tab on `./rclonex` must not run an untrusted file). The bash shim uses bash-completion's
  `_get_comp_words_by_ref -n =:` and `_filedir` when loaded. There is no
  `rclonex completion` command and no `eval` (D100).

## Configuration

```
${XDG_CONFIG_HOME:-$HOME/.config}/rclonex/
  rclonex.conf            # optional global defaults
  pairs.d/<pair>.conf     # one file per pair
```

`RCLONEX_CONFIG_DIR` overrides the directory, which is useful in tests.

- Pair ID = the file name without `.conf`, matching
  `^[A-Za-z0-9][A-Za-z0-9_-]*$`. Only `*.conf` regular files are loaded. Symlinks,
  dotfiles, and other suffixes (for example `.conf.disabled`) are ignored, so
  renaming a file disables its pair.
- Files are **parsed as data and never sourced or `eval`ed**. Format:
  `KEY=value`, `KEY="value"`, or `KEY='value'`, one per line. Blank lines and
  full-line `#` comments are allowed. There is no escape processing and no
  variable expansion, except that a leading `~/` or `$HOME/` in path values
  becomes `$HOME/`. A key not allowed in that file ("not allowed here",
  listing the allowed keys), a duplicate key, or a malformed line is an
  error reported as `file:line`.
- Pair keys:

  | Key | Required | Meaning |
  |---|---|---|
  | `REMOTE` | yes | `remote:path`; the remote must exist in `rclone listremotes` |
  | `LOCAL` | yes | Absolute local directory (sync side or mount point). Not `/` and not `$HOME` itself, because a `pull` there would delete user data. |
  | `SYNC_MODE` | for `sync` | `push`, `pull`, `bisync`, `copy-push`, `copy-pull`, `move-push`, or `move-pull`; no default. Also decides the pair kind (below). |
  | `FILTER_FROM` | no | Path passed as `--filter-from` to sync and mount |
  | `MOUNT_VOL_NAME` | no | Passed as `--volname` and `--devname` (D38); only `--devname` works on Linux. Pair-only, not a global default. |
  | `MOUNT_CACHE_MODE` | no | `off`, `minimal`, `writes`, or `full` (default `writes`) |
  | `MOUNT_CACHE_DIR` | no | Default `$HOME/.cache/rclone` |
  | `MOUNT_CACHE_MAX_SIZE` | no | Default `1G` (rclone size syntax) |
  | `MOUNT_CACHE_MAX_AGE` | no | Default `720h` (rclone duration syntax) |
  | `SCHEDULE` | no | Sync pairs: `<n>m` (n divides 60), `<n>h` (n divides 24), `1d`, or a systemd calendar expression (D71) |
  | `SCHEDULE_AC_POWER` | no | `true` or `false` (default `false`) |
  | `SCHEDULE_RANDOM_DELAY` | no | `^[1-9][0-9]*[smh]$`, or `0` for none |

- **Pair kinds:** a pair with `SYNC_MODE` is a sync pair, one without it is a
  mount pair. `sync` refuses mount pairs and any `LOCAL` that is currently a
  mount point; `mount` and `service enable` refuse sync pairs. To keep an
  offline copy and a mount of the same remote, use two pairs with different
  `LOCAL` directories. `MOUNT_*` keys only apply to mount pairs, `SCHEDULE*`
  keys only to sync pairs (`PAIR_SCHEDULE_KEYS`).
- `rclonex.conf` accepts only the `MOUNT_CACHE_*` keys, `FILTER_FROM`,
  `SCHEDULE_AC_POWER`, and `SCHEDULE_RANDOM_DELAY` as defaults (`SCHEDULE`
  there is an error, D84). A pair's own value always wins. `MOUNT_*` keys left in a sync
  pair's file are ignored, not errors (D46).
- `RCLONE_ARG` (D57–D65) passes extra rclone flags, one argument per line,
  so nothing is ever split. It is the only key that may repeat, is allowed
  only in pair files, is not in `PAIR_KEYS` (`PAIR_ARG_KEY`), and is read by
  `pair_load <pair> <config> [args]`. A value must start with `-` and is
  literal (no `~` expansion); nothing else is checked. The values go after
  rclonex's own arguments and before the `--` args. `add`/`edit` never write
  it (`edit --set/--unset RCLONE_ARG` exits 2); `edit` lists it read-only and
  warns when `SYNC_MODE` is added or removed; `list` shows the count in an
  `ARGS` column; `check` prints an INFO count. User docs:
  `docs/advanced-features.md`.

Example:

```ini
# ~/.config/rclonex/pairs.d/documents.conf
REMOTE="onedrive:Documents"
LOCAL="~/Documents"
SYNC_MODE="bisync"
```

### Stale mounts (D33–D36)

A stale mount is listed in `/proc/self/mountinfo` while its rclone process is
gone; any access fails with `Transport endpoint is not connected`. It is left
behind when rclone's unmount fails (for example Ctrl+C on `mount
--foreground` while LOCAL is busy) or rclone crashes. `lib/fuse.sh` reports
`mounted` (`mountpoint -q`), `stale`, or `none` (`RCLONEX_MOUNTINFO_FILE`
overrides the table in tests). `mount`, `service enable`, and `unmount` clear
a stale LOCAL with `fusermount3 -u`, then `-uz` when busy; a lazy unmount is
never used on a live mount. `list` shows `stale`, `check` warns, `sync` and
`remove` refuse it like a mount.

## Services

- The unit is `${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/rclonex-<pair>.service`.
  `RCLONEX_UNIT_DIR` overrides the directory for tests. The first line is
  `# Managed by rclonex`, and rclonex only modifies or removes units that have
  this marker.
- The unit holds no rclone flags. Its command is
  `ExecStart=<abs path to $RCLONEX_ROOT/rclonex> mount --foreground <pair>`,
  so the pair file is the only source of settings. After the pair file changes,
  `service restart` applies the edit. Escape arguments for systemd: double
  `%` and `$`, and quote values containing whitespace, quotes, `\`, or `;`.
- Unit body: `Type=notify`, `Restart=on-failure`, and
  `WantedBy=default.target`. There is no `After=`/`Wants=network-online.target`,
  because that target belongs to the system manager and a user unit can't order
  against it; `Restart=on-failure` covers login before the network is ready.
  There is no `ExecStop`, because rclone unmounts on SIGTERM. `RestartSec=10s`
  keeps restarts within systemd's start limit while the network comes up.
- Write to a temp file in the unit directory, then `ln` it into place for a
  new unit (atomic, never overwrites) or `mv -f` over a managed one. An
  unchanged unit is not rewritten. A unit rewritten while active is not
  restarted automatically (a restart unmounts); `enable` says to run
  `service restart`. `disable` keeps the unit file when stopping fails. Run
  `systemctl --user daemon-reload` after every write or removal. `enable`
  creates LOCAL if it is missing and refuses a LOCAL that is not empty.
- `mount` refuses while the pair's unit is active, except inside that very
  unit (`/proc/self/cgroup` ends with `/rclonex-<pair>.service`).
  `RCLONEX_CGROUP_FILE` overrides that path for tests.
- The service sees the user manager's environment, not the shell's: `enable`
  and `check` warn when rclone's directory is not on the manager's `PATH` or
  `RCLONE_CONFIG` differs there.
- Without linger, user services start only at login. `check` and
  `service enable` report this and print `loginctl enable-linger "$USER"`; they
  never run it.

## Schedules

Spec: `docs/specs/12b-schedule.md` (D69–D84). User docs: `docs/schedule.md`.

- Units: `rclonex-<pair>.timer` (`OnCalendar=`, `Persistent=true`, optional
  `RandomizedDelaySec=`, `WantedBy=timers.target`) and
  `rclonex-<pair>.service` (`Type=oneshot`, `ExecCondition=<rclonex> schedule
  ready <pair>`, `ExecStart=<rclonex> sync <pair> -y`,
  `SuccessExitStatus=130 143`, `KillMode=mixed` (D85),
  `OnFailure=rclonex-notify@%n.service`,
  optional `ConditionACPower=true`). The shared template
  `rclonex-notify@.service` runs `schedule notify %i`; it is written by
  `enable` and removed with the last schedule. Names with `@` are never pairs.
- Every unit's second line is `# Kind: mount|schedule|notify` (`unit_kind`;
  none means mount, D70). `unit_mount_active` is what `mount`, `unmount`,
  and `edit` check (G3); `service` refuses schedule units and `status`
  lists mount units only.
- `SCHEDULE` is checked by `lib/schedule.sh`, never by the parser, so
  `list` and `sync` never run `systemd-analyze`. Shorthands map to fixed
  expressions without it; anything else is normalized by `systemd-analyze
  calendar`.
- `ready` exits 1 (skip, no failure notice) only when the configured remote
  is unreachable or the pair's sync lock is held (G1); everything else lets
  `sync` fail loudly. `notify` uses `notify-send` when present and always
  exits 0.
- `enable` needs systemd 243 (`ExecCondition=`), refuses mount pairs,
  unmanaged units, and a pair with a mount service; it writes only changed
  files and restarts an active timer when a unit changed. No linger
  warning (D79). `restart` rebuilds from the pair file; `disable` keeps the
  `SCHEDULE*` keys and keeps the units when stopping fails.
- `edit` refuses to remove `SYNC_MODE` or `SCHEDULE` while a timer exists,
  warns to `schedule restart` after a `SCHEDULE*` change (`--global` lists
  every schedule) and when a new mode deletes files. `remove` refuses a pair with a schedule. `list` shows a
  sync pair's timer state and a `SCHEDULE` column (9th porcelain field).

## install.sh

A bootstrap, run without a clone:
`curl -fsSL https://raw.githubusercontent.com/hadi-susanto/rclonex/main/install.sh | bash`
(flags through `bash -s -- ...`), or `./install.sh` inside a clone.
Options: `[--dir DIR] [--branch B] [--bin-dir DIR] [--force] [--uninstall]`.

- It refuses to run as root and refuses Bash older than 4.4. Its guards and
  `main` run when it is executed or piped, not when sourced, so tests can
  source it (D20).
- It never uses `sudo` and never installs packages (D29).
- Run next to an `rclonex` entrypoint, it uses that clone (D31). Otherwise it
  clones into `${RCLONEX_DIR:-$PWD/rclonex}` (D26), over SSH when GitHub
  accepts the user's key, else HTTPS (D28), or fast-forwards an existing
  rclonex clone there and refuses any other path (D30).
- It symlinks `<clone>/rclonex` to `${RCLONEX_BIN_DIR:-$HOME/.local/bin}/rclonex`.
  `--dir` and `--bin-dir` are made absolute first (D25).
  An existing file or link is replaced only with `--force`, or when the link
  already points to this clone.
- It links `<clone>/completion/rclonex.bash` to
  `${BASH_COMPLETION_USER_DIR:-${XDG_DATA_HOME:-~/.local/share}/bash-completion}/completions/rclonex`
  with the same `--force` rule, but every problem there only warns; it warns
  when bash-completion is missing (`RCLONEX_BASH_COMPLETION_FILE` overrides
  its path in tests) and prints the zsh `fpath` line. It never edits rc
  files (D100).
- It creates the config dir and an empty `pairs.d/` if missing, and never
  touches existing config.
- It warns, without failing, when the bin dir is not on `PATH` or when
  `rclone` or `fusermount3`/`fusermount` is missing.
- `--uninstall` removes the link, and the completion link, only if it
  points into an rclonex clone (D32). It never deletes the clone, config, or units, but prints how to
  remove them (`service disable` or `schedule disable`, then the clone and
  the config dir).
- It is standalone: it carries its own small log helpers and does not source
  `lib/`.

## Conventions

- Logs go to stderr through `log_info`/`log_warn`/`log_error`/`log_success`.
  Data (`list`, `--porcelain`, `status`) goes to stdout. Log prefixes are all
  six characters wide: `[INFO]`, `[WARN]`, `[ERR ]`, `[ OK ]`. Only the prefix
  is colored.
- Colors respect `NO_COLOR` and `FORCE_COLOR`: stderr's TTY decides colors for
  logs, stdout's TTY decides them for tables.
- Prompts go through `lib/prompt.sh` (`ask_text`, `ask_valid_text`,
  `ask_confirm`, `ask_choice`), `read -e` (readline) prompts on stderr that
  never write to stdout. Every prompt uses readline, because switching
  between plain `read` and readline loses typed-ahead or pasted input.
  There is no dialog (whiptail) backend (D37): a dialog would hide the output
  a prompt refers to, such as the `sync` plan. See `lib/AGENTS.md`.

## Validation

Follow the checklist in `AGENTS.md`. In addition:

- Run `shellcheck -x` (version 0.11.0, the one CI pins) from the repo root so
  `source` paths resolve.
- Run `tests/run.sh`. It must pass. New behavior gets tests in
  `tests/test_<area>.sh`, which assert on the mock call log instead of
  touching real tools. See `tests/AGENTS.md`.
- CI (`.github/workflows/ci.yml`) runs `shellcheck -x` and `tests/run.sh`
  on every push and pull request.
- Check the user docs (`README.md`, `docs/*.md`) and this file against the
  change. `tests/test_docs.sh` runs their `rclonex` examples and checks
  their relative links.

## Suggested implementation order

The detailed per-branch plan is in `docs/specs/`.

1. `lib/color.sh`, `lib/log.sh`, `rclonex`, `cmd/main.sh`, `cmd/help.sh`
2. `lib/pairs.sh` (parser and validation), `lib/prompt.sh`, then `list`,
   `add`, `edit`
3. `lib/rclone.sh`, then `check` and `sync`
4. `mount`, `unmount`, then `lib/systemd.sh`, `service`, and `remove`
5. `install.sh`, `README.md`

A whiptail prompt backend (once step 6) was dropped (D37).
