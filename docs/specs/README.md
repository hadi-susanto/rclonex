# Implementation Specs

One spec per feature branch. Each branch is opened as a PR against `main` and
squash-merged by the maintainer. `CLAUDE.md` stays the product
spec and the `AGENTS.md` files stay the coding rules. These files only cut that
spec into shippable steps and fill in the details it leaves open.

| # | Branch | Spec | Depends on |
|---|---|---|---|
| 1 | `feature/core` | [01-core.md](01-core.md) | — |
| 2 | `feature/pairs` | [02-pairs.md](02-pairs.md) | 1 |
| 3 | `feature/sync-check` | [03-sync-check.md](03-sync-check.md) | 2 |
| 4a | `feature/mount` | [04a-mount.md](04a-mount.md) | 3 |
| 4b | `feature/service` | [04b-service.md](04b-service.md) | 4a |
| 4c | `fix/stale-mount` | [04c-stale-mount.md](04c-stale-mount.md) | 5 |
| 5 | `feature/install` | [05-install.md](05-install.md) | 4b |
| 6 | ~~`feature/whiptail`~~ dropped (D37); `chore/drop-whiptail` | [06-whiptail.md](06-whiptail.md) | 5 |
| 7 | `feature/mount-config` | [07-mount-config.md](07-mount-config.md) | 6 |
| 8 | `feature/copy-move` | [08-copy-move.md](08-copy-move.md) | 7 |
| 9a | `feature/rclone-passthrough` | [09a-rclone-passthrough.md](09a-rclone-passthrough.md) | 8 |
| 9b | `feature/rclone-arg` | [09b-rclone-arg.md](09b-rclone-arg.md) | 9a |
| 10 | `docs/split-readme` | [10-docs-split.md](10-docs-split.md) | 9b |
| 11 | `chore/service-subcommands` | [11-service-subcommands.md](11-service-subcommands.md) | 10 |
| 12a | `feature/sync-lock` | [12a-sync-lock.md](12a-sync-lock.md) | 11 |
| 12b | `feature/schedule` | [12b-schedule.md](12b-schedule.md) | 12a |
| 12c | `fix/sync-interrupt` | [12c-sync-interrupt.md](12c-sync-interrupt.md) | 12b |
| 13 | `feature/log` | [13-log.md](13-log.md) | 12b |
| 14 | `feature/completion` | [14-completion.md](14-completion.md) | 13 |

## Rules for every branch

- Branch from an up-to-date `main`. One branch per spec. Split a spec into
  `feature/<name>-a`/`-b` if it grows too big for one review.
- `main` must work after every merge. The router (`cmd/main.sh`) and
  `cmd/help.sh` list only commands that are implemented, and each branch adds
  its own commands to both.
- Everything that needs mount or systemd state (`list` MOUNTED/SERVICE
  columns, `remove`, the `edit` restart warning, and the unit, linger and
  fusermount checks in `check`) lands in step 4 (4a for mounts, 4b for
  units), when the libraries that own that state exist.
- When a branch pins down behavior that `CLAUDE.md` leaves open, update
  `CLAUDE.md` in the same branch. `README.md` is written in step 5 and kept in
  sync after that; from step 10 the user docs are `README.md` plus
  `docs/*.md` (D66).
- Commits are unsigned and authored by hadi-susanto (set in the repo's local
  git config).

## Definition of done (every branch)

1. `bash -n` passes on every changed script.
2. `shellcheck -x` passes when run from the repo root.
3. The spec's tests are written in `tests/test_<area>.sh` and
   `tests/run.sh` passes. The harness from step 1 provides the sandbox:
   - A temp `HOME` with `XDG_*` unset, and `RCLONEX_CONFIG_DIR` and
     `RCLONEX_UNIT_DIR` pointing inside it.
   - Mocks first on `PATH` that log their arguments, which tests assert on.
   - No real remote, mount, or systemd change. See `tests/AGENTS.md`.
4. CI is green on the PR.
5. `CLAUDE.md` and the user docs (`README.md` from step 5, `docs/*.md` from
   step 10) match the new behavior.
6. The diff has no unrelated changes.

Commits within a branch should be small. An intermediate commit may fail the
checks, but the branch's last commit must pass all of them.

## Decisions proposed in these specs

These choices go beyond `CLAUDE.md`. Confirm or change them before the branch
that introduces them. Confirmed ones are marked.

| # | Decision | Spec |
|---|---|---|
| D1 | **Confirmed.** Public pair functions follow the `pair_*` prefix rule: `pair_load`, not `load_pair` as in the `AGENTS.md` examples. The examples are updated to match. | 02 |
| D2 | **Confirmed.** `edit` edits a temporary copy and replaces the pair file only after the copy validates, so a broken edit never lands. | 02 |
| D3 | **Confirmed.** `LOCAL` may not be `/` or `$HOME` itself, because a `pull` there would delete user data. | 02 |
| D4 | **Confirmed.** `remove` moves from step 2 to step 4b, because it must refuse mounted pairs and pairs with units. | 02, 04b |
| D5 | **Confirmed.** A new `lib/fuse.sh` owns finding `fusermount3`/`fusermount`, detecting mount points (`mountpoint -q`), and unmounting, so a future FUSE change stays in one library. | 04a |
| D6 | ~~`mountpoint` is added to the list of mocked executables.~~ Resolved: the step 1 harness mocks it from the start. | 01 |
| D7 | **Confirmed.** `sync` checks that the remote exists and is reachable before running, and on a `bisync` failure prints a hint about `--resync` without adding it. | 03 |
| D8 | **Confirmed.** `mount` creates a missing `LOCAL` and refuses a non-empty one, the same way `service enable` does. | 04a |
| D9 | **Confirmed.** `--resync` on a pair whose mode is not `bisync` is a usage error (exit 2). | 03 |
| D10 | **Confirmed.** Units get `RestartSec=10s`, hard-coded for now (a CLI option may make it configurable later). With the systemd default of 100ms, a start before the network is up uses up the start limit in under a second and the unit fails for good. | 04b |
| D11 | **Confirmed.** `mount` lets a pair whose service is active through when the process runs inside that very unit (checked through `/proc/self/cgroup`; tests point `RCLONEX_CGROUP_FILE` at a fixture, the only way to reach the command's separate process). Otherwise the service's own `ExecStart` would be refused while the unit is `activating`. | 04b |
| D12 | **Confirmed.** `service enable` and `check` warn when rclone's directory is not on the systemd user manager's `PATH`, for example rclone installed in `~/.local/bin`. | 04b |
| D13 | **Confirmed.** Sync pairs and mount pairs are separate, decided by `SYNC_MODE`: set means a sync pair (`mount` and `service enable` refuse it), empty means a mount pair (`sync` refuses it). `sync` also refuses a `LOCAL` that is a mount point. An offline copy plus a mount of the same remote needs two pairs. | 04a, 04b |
| D14 | **Confirmed.** `service enable` on an existing managed unit rewrites it only when the content changed. When it changed while the unit is active, it warns to run `service restart` and never restarts by itself, because a restart unmounts. | 04b |
| D15 | **Confirmed.** `edit` refuses to add `SYNC_MODE` to a pair that has a unit (run `service disable` first); otherwise the service would refuse to mount its own pair on every restart. | 04b |
| D16 | **Confirmed.** `service disable` keeps the unit file and exits 1 when `disable --now` fails (for example files still open in the mount), so a running mount never loses its unit. | 04b |
| D17 | **Confirmed.** `service status --porcelain` prints tab-separated rows without a header, like `list --porcelain`. | 04b |
| D18 | **Confirmed.** `service enable` and `check` warn when `RCLONE_CONFIG` is set in the shell but not (or differently) in the systemd user manager's environment, because the service would not see it. | 04b |
| D19 | **Confirmed.** The minimum is Bash 4.4, not 4.3: before 4.4, `"${arr[@]}"` of an empty array is an unbound variable under `set -u`. The `rclonex` entrypoint and `install.sh` refuse older versions. | 05 |
| D20 | **Confirmed.** `install.sh` runs its guards and `main` when executed or piped into `bash`, not when sourced, so tests source it and call `__refuse_root 0` and `__require_bash 4 3` (`EUID` and `BASH_VERSINFO` are read-only). | 05 |
| D21 | **Confirmed.** A test runs every `rclonex ...` line in the README's bash blocks against the mocks and fails on exit 2, so the docs cannot drift from the CLI. Other commands in the README are not run. | 05 |
| D22 | **Confirmed.** `install.sh --uninstall` never refuses because of units. It lists `rclonex service disable <pair>` for each managed unit and warns that deleting the clone breaks them, since units run `<repo>/rclonex` directly. | 05 |
| D23 | **Confirmed.** When the bin dir is not on `PATH`, `install.sh` prints one generic `export PATH=...` line for `~/.bashrc` or `~/.profile`, without detecting the shell. | 05 |
| D24 | **Confirmed.** The `rclonex` entrypoint's Bash check is an inline top-level guard, its only logic besides resolving paths. It is untested because `BASH_VERSINFO` cannot be faked; `install.sh` tests the same comparison. | 05 |
| D25 | **Confirmed.** `install.sh` makes `--bin-dir`/`--dir` (and their environment variables) absolute with `readlink -m` and uses only the resolved path. | 05 |
| D26 | **Confirmed.** `install.sh` is a bootstrap: `curl -fsSL .../install.sh \| bash` clones the repo into `./rclonex` under the current directory (`--dir`/`RCLONEX_DIR` to change it), like the `bootstrap.sh` of mint-provisioner and system-toolkit. The README states the location clearly, since services run from the clone. | 05 |
| D27 | **Confirmed.** Options are flags that also work through the pipe (`bash -s -- --force`). `--dir`, `--branch`, and `--bin-dir` fall back to `RCLONEX_DIR`, `RCLONEX_BRANCH`, and `RCLONEX_BIN_DIR`; `--force` and `--uninstall` are flags only. | 05 |
| D28 | **Confirmed.** A fresh clone uses SSH when `ssh -T git@github.com` reports successful authentication, otherwise HTTPS. The probe never accepts a new host key (`StrictHostKeyChecking=yes`), so an unknown github.com key means HTTPS. | 05 |
| D29 | **Confirmed.** No `sudo` and no package installs: a missing `git` is an error with a printed hint; missing rclone or fusermount only warn. | 05 |
| D30 | **Confirmed.** An existing rclonex clone at `--dir`, owned by the current user, is updated with `git pull --ff-only` (`--branch` is ignored with a warning); any other existing path is refused. | 05 |
| D31 | **Confirmed.** Run as a file next to an `rclonex` entrypoint (`./install.sh` in a clone), it uses that clone and never clones or pulls. | 05 |
| D32 | **Confirmed.** `--uninstall` removes the link when it points into the local clone or any rclonex clone, so it needs no `--dir`. It never deletes the clone or the config; it prints how. | 05 |
| D33 | **Confirmed.** `fuse_mount_state` reports `mounted`, `stale`, or `none`: `mountpoint -q` decides `mounted`; a mount point still listed in `/proc/self/mountinfo` (`RCLONEX_MOUNTINFO_FILE` in tests) is `stale`. `fuse_is_mounted` counts both. | 04c |
| D34 | **Confirmed.** `mount` (including `--foreground`, the service's `ExecStart`) and `service enable` clear a stale LOCAL themselves (`-u`, then `-uz`), so a service whose rclone crashed recovers on restart. A lazy unmount is used only for stale mounts. | 04c |
| D35 | **Confirmed.** `unmount` clears a stale LOCAL, `list` shows `stale`, `check` warns, and `sync`/`remove` refuse it like any mount. | 04c |
| D36 | **Confirmed.** Ctrl+C on `mount --foreground` while LOCAL is busy can leave a stale mount; rclonex cannot prevent it after `exec`, so it is documented and the next `mount` or `unmount` recovers. | 04c |
| D37 | **Confirmed.** Step 6 is dropped: no whiptail backend. Most of rclonex's prompts confirm or correct something printed just before (the `sync` plan, validation errors), and a dialog would hide that output. `prompt.sh` keeps only the `read` prompts (the former `__prompt-basic.sh` is merged into it), and `RCLONEX_PROMPT` is gone. | 06 |
| D38 | **Confirmed.** `MOUNT_VOL_NAME` passes both `--volname` and `--devname`. On Linux only `--devname` has an effect (the mount table); file managers show the folder name. Pair-only, not a global default. | 07 |
| D39 | **Confirmed.** No `configure` command: `add` and `edit` cover mount settings, and `edit --global` covers `rclonex.conf`. | 07 |
| D40 | **Confirmed.** Mount flags and a sync mode are mutually exclusive on `add`: a mount flag is accepted only without `-s` or with `-s none`, and makes a mount pair; with `-s push\|pull\|bisync` it is a usage error. | 07 |
| D41 | **Confirmed.** An empty value unsets a key, so it falls back to `rclonex.conf` or the built-in default. `add` leaves unanswered keys out of the file for the same reason. | 07 |
| D42 | **Confirmed.** `edit` is interactive by default, and `--set KEY=VALUE` / `--unset KEY` are the scripted forms (`--set KEY=` with an empty value also unsets). The `-e`/`--editor` mode first planned here was dropped (D47). | 07 |
| D43 | **Confirmed.** Interactive `edit`, `--set`, and `--unset` change files line by line (`pair_apply_changes`): matching key lines are replaced or dropped, every other line is copied as is into a temp file, missing keys are appended, and the temp file replaces the original only after it validates. Comments and order survive. | 07 |
| D44 | **Confirmed.** `edit --global` edits `rclonex.conf` with the same modes. A missing file is created from a commented template that sets nothing, even when the edit is cancelled or changes nothing. | 07 |
| D45 | **Confirmed.** Saving `rclonex.conf` warns once, listing every pair whose service is active and telling the user to run `service restart`; it never restarts anything. | 07 |
| D46 | **Confirmed.** `MOUNT_*` keys already present in a sync pair's file stay valid (ignored, as today), so existing files keep loading. Only new edits refuse them. | 07 |
| D47 | **Confirmed.** No editor mode: `edit -e` is dropped. The interactive edit and `--set`/`--unset` cover every key, and editing the file by hand gives the same result, so `-e` was overhead. Hand edits are checked afterwards with `rclonex check`, which also fails a sync pair that has a service (the D15 case `edit` refuses). | 07 |
| D48 | **Confirmed.** `SYNC_MODE` gains `copy-push`, `copy-pull`, `move-push`, and `move-pull`, run by `sync` with `rclone copy`/`rclone move`. The direction is part of the value because copy and move work both ways. `push`, `pull`, and `bisync` are not renamed. | 08 |
| D49 | **Confirmed.** Copy and move are plain: only `--filter-from` and `--dry-run` are added, so `move` leaves the source's empty directories (no `--delete-empty-src-dirs`). Extra rclone flags come in a later spec. | 08 |
| D50 | **Confirmed.** The `LOCAL` rules (D3: not `/`, not `$HOME`) apply to every mode, including `copy-pull`, which deletes nothing. | 08 |
| D51 | **Confirmed.** `move-push` and `move-pull` show the plan and ask for confirmation like `push`/`pull`, because they delete moved files from the source. `copy-push` and `copy-pull` do not ask, like `bisync`, although they overwrite destination files that differ. | 08 |
| D52 | **Confirmed.** `lib/pairs.sh` owns the mode table (`PAIR_SYNC_MODES`, `pair_sync_mode_info` with `DIRECTION` and `DELETES`). Validation, `add`, `edit`, and `sync`'s confirmation, plan, and LOCAL check read it instead of comparing mode names. `rclone_sync_args` keeps its own `case`, because `rclone.sh` may not source `pairs.sh`. | 08 |
| D53 | **Confirmed.** `sync` and `mount` pass every argument after `--` to rclone unchanged and in order; pairs come before `--`. Unknown options before `--` stay errors: there is no implicit passthrough, because rclonex cannot tell a flag's value from a pair name without rclone's flag table. | 09a |
| D54 | **Confirmed.** The `--` args come after every argument rclonex builds (and after `RCLONE_ARG`, 09b), before `--daemon`, and go to every pair of a multi-pair `sync`. rclonex does not check them, and they do not change whether `sync` asks for confirmation. | 09a |
| D55 | **Confirmed.** `mount` refuses `--daemon` and `--daemon=<value>` after `--` with exit 2, because rclonex chooses background or foreground itself. Other `--daemon-*` flags pass. `sync` refuses nothing. | 09a |
| D56 | **Confirmed.** `sync` and `mount` log the full rclone command (`%q`-quoted, `rclone_command_line`), and the `sync` plan shows it under each pair, so extra flags are visible before confirming and easy to debug. `rclone_sync_args` and `rclone_mount_args` take an optional extra args array. | 09a |
| D57 | **Confirmed.** `RCLONE_ARG` passes extra rclone flags on every run, one argument per line. It is the only key that may repeat; the lines keep their order and come after every argument rclonex builds and before the `--` args, for the pair's sync command or its mount. | 09b |
| D58 | **Confirmed.** A value must be non-empty and start with `-` (a flag and its value on one line as `--flag=value`), or the pair is invalid; extra args are flags, and the rule turns a flag and its value on two lines into a clear `file:line` error. Values are literal (no `~` expansion). Nothing else is checked, not even `--daemon`: duplicates, conflicts with rclonex's own flags (the last one wins in rclone), and flags the command does not accept are the user's responsibility. | 09b |
| D59 | **Confirmed.** `RCLONE_ARG` is allowed only in pair files; in `rclonex.conf` it is an error ("only allowed in pair files"). | 09b |
| D60 | **Confirmed.** `add` and `edit` never write `RCLONE_ARG`. `edit --set`/`--unset RCLONE_ARG` exit 2 with a hand-edit hint, every other edit keeps the lines unchanged, and `add` and `edit` print where to add them by hand. | 09b |
| D61 | **Confirmed.** `pair_load`, `pair_load_file`, and `pair_read_values` take an optional nameref for the args array; the args are validated whether or not it is passed, so existing callers stay unchanged. `RCLONE_ARG` is not in `PAIR_KEYS`. | 09b |
| D62 | **Confirmed.** `check` prints an INFO line with the argument count and fails `rclonex.conf` when it holds `RCLONE_ARG`; it does not check the flags themselves. | 09b |
| D63 | **Confirmed.** `docs/advanced-features.md` (created in 09a for `--`) gets an `RCLONE_ARG` section: format, precedence (including the same flag in `RCLONE_ARG` and after `--`), which command gets the flags, the `--daemon` warning, logging, and the steps after a hand edit (`check`, `service restart`, `sync --dry-run`). | 09b |
| D64 | **Confirmed.** `list` adds a last `ARGS` column with the number of `RCLONE_ARG` lines (`-` for none); `--porcelain` appends it as the 8th field (`0` for none). The flags themselves are shown by `edit` and `check`. | 09b |
| D65 | **Confirmed.** Interactive `edit` lists a pair's `RCLONE_ARG` values read-only before the prompts. Adding or removing `SYNC_MODE` on a pair with args saves and warns that the args must fit the new command; it is not refused. | 09b |
| D66 | **Confirmed.** User docs are split by topic: `README.md` stays the landing page (requirements, install, quick start, links, safety notes) and the details move to lowercase `docs/configuration.md`, `docs/commands.md`, and `docs/services.md`; `docs/advanced-features.md` stays where it is. A new feature gets its own page (`docs/<feature>.md`). `tests/test_docs.sh` (renamed from `test_readme.sh`, D21) runs the `rclonex` examples of every user doc and checks their relative links and anchors. | 10 |
| D67 | **Confirmed.** A command whose actions share little routes each action to a sub-command script `cmd/<command>/<action>.sh`, started with `exec bash` by the command script, which only picks the action. `service` is split first; `schedule` follows the same layout. Options may come before the action; a second action word is refused, so a pair named like an action goes after `--`. Each sub-command parses only its own options, and code two sub-commands share goes to `lib/`. | 11 |
| D68 | **Confirmed.** `sync` takes a per-pair `flock` lock (`lib/lock.sh`) for each pair's run, `--dry-run` included, in `$RCLONEX_LOCK_DIR`, else `$XDG_RUNTIME_DIR/rclonex`, else `${XDG_STATE_HOME:-~/.local/state}/rclonex/locks`. A locked pair fails at once with the holder's PID and the lock path (no `--wait`); rclonex never suggests deleting the file. `flock` is required: without it no pair syncs and `check` FAILs. Locks are per pair name, not per LOCAL. After every failed bisync, a hint says rclone's own bisync lock may be held by another (for example manual) bisync or left by an interrupted run. | 12a |
| D69 | **Confirmed.** `schedule enable\|disable\|status\|restart` mirrors `service` as sub-commands (D67), plus the unit-only `ready` (`ExecCondition=`) and `notify` (failure notice). | 12b |
| D70 | **Confirmed.** A schedule is `rclonex-<pair>.service` (oneshot, `sync <pair> -y`) plus `rclonex-<pair>.timer`. Every unit rclonex writes has a second marker line `# Kind: mount\|schedule\|notify` (none means mount). A shared `rclonex-notify@.service` template sends failure notices; unit names with `@` are never pairs. | 12b |
| D71 | **Confirmed.** `SCHEDULE` is `<n>m` (n divides 60), `<n>h` (n divides 24), `1d`, or a calendar expression, normalized by `systemd-analyze calendar` into `OnCalendar=`. Only `lib/schedule.sh` runs `systemd-analyze`; the parser accepts any non-empty value. | 12b |
| D72 | **Confirmed.** `SCHEDULE_AC_POWER` (`true`/`false`) and `SCHEDULE_RANDOM_DELAY` (`<n>s\|m\|h`) are sync-pair keys (pair files only until D84). | 12b |
| D73 | **Confirmed.** `schedule enable` shows the plan and asks for every sync mode unless `-y`; exit 2 without a terminal. | 12b |
| D74 | **Confirmed.** `enable` options are written to the pair file first; a missing `SCHEDULE` is asked on a terminal, else exit 2; no default. | 12b |
| D75 | **Confirmed.** `enable` on a `bisync` pair always warns that the first run needs `--resync`; it never refuses. | 12b |
| D76 | **Confirmed.** `restart` rebuilds the units from the pair file and restarts only the timer; `enable` restarts an active timer whose units changed. | 12b |
| D77 | **Confirmed.** `schedule ready` skips a run (exit 1) only when a configured remote is unreachable or another sync holds the pair's lock; anything else lets `sync` run and fail. | 12b |
| D78 | **Confirmed.** `OnFailure=rclonex-notify@%n.service` runs `rclonex schedule notify`, which uses `notify-send` when present and otherwise only logs. `SuccessExitStatus=130 143` keeps interrupted runs from counting as failures. | 12b |
| D79 | **Confirmed.** `schedule enable` prints no linger warning. | 12b |
| D80 | **Confirmed.** `add` takes `--schedule`, `--on-ac-power`, `--random-delay` and asks "Run it on a schedule?" for sync pairs on a terminal; `edit` asks the keys for sync pairs. With a schedule, removing `SYNC_MODE` or unsetting `SCHEDULE` is refused, schedule edits warn to restart, and a switch to a deleting mode warns. | 12b |
| D81 | **Confirmed.** `list` shows the timer in `ENABLED`/`ACTIVE` for sync pairs and appends `SCHEDULE`. `check`, `remove`, `service`, `mount`, `unmount`, `edit`, and `install.sh --uninstall` know the unit kind (`unit_kind`, `unit_mount_active`); `enable` and `check` require systemd 243. | 12b |
| D82 | **Confirmed.** `schedule status` columns: pair, enabled, next run, last run, result, schedule, pair file, managed; times as systemd prints them. | 12b |
| D83 | **Confirmed.** `docs/schedule.md` is the user page, with an `OnCalendar` primer and a cron table. | 12b |
| D84 | **Confirmed.** `rclonex.conf` may set `SCHEDULE_AC_POWER` and `SCHEDULE_RANDOM_DELAY` as defaults; `SCHEDULE_RANDOM_DELAY=0` means none, so a pair can opt out. `edit --global` lists the schedules to restart. | 12b |
| D85 | **Confirmed.** rclone exit 130 (SIGINT) or 143 (SIGTERM), from the transfer or the remote check, means interrupted: `sync` warns, runs no further pair, and exits with that status. `rclone_run` runs rclone under a function-scoped trap that forwards SIGTERM (not SIGINT, which the terminal already delivers; a second signal right after the first kills rclone before it cleans up), so `kill <holder>` stops rclone too. Schedule units get `KillMode=mixed`, so rclone gets `systemctl stop`'s SIGTERM once. | 12c |
| D86 | **Confirmed.** `rclonex log <pair>` runs `exec journalctl --user` for the pair's units; the pager, follow, and exit status are journalctl's. | 13 |
| D87 | **Confirmed.** It always queries `rclonex-<pair>.service` and `rclonex-<pair>.timer` (not the notify instance) and needs only a valid pair ID, so past runs stay readable after `disable`/`remove`; an INFO line when there is neither a pair file nor a unit. | 13 |
| D88 | **Confirmed.** `--last` shows the latest service run by the newest invocation ID (`_SYSTEMD_INVOCATION_ID`/`USER_INVOCATION_ID`) in the unit's last 20 entries, a skipped run included; no ID → WARN and the plain query. Not `systemctl show` (empty after reboot) or `--invocation=` (systemd 257). | 13 |
| D89 | **Confirmed.** Manual runs are not covered; no severity levels; the docs recommend `RCLONE_ARG="--verbose"` for units. | 13 |
| D90 | **Confirmed.** Options `-n/--lines` (default 100, or `all`), `-f/--follow`, `--since`, `--last`, and `--` passthrough, unchecked; spaced forms only, no `--until`. | 13 |
| D91 | **Confirmed.** `unit_journal_hint` and the `schedule notify` body point to `rclonex log <pair> --last`. | 13 |
| D92 | **Confirmed.** Bash and zsh completion through a hidden `rclonex __complete <words>...` (`cmd/complete.sh`); `completion/rclonex.bash` and `completion/_rclonex` only pass the words and apply the result, like mint-provisioner. | 14 |
| D93 | **Confirmed.** `__complete` prints one candidate per line; a first line `@files`/`@dirs` hands path completion to the shell; candidates ending in `=` or `:` get no trailing space; always exit 0, stderr silenced. | 14 |
| D94 | **Confirmed.** `__complete` reads only files (pairs.d, `rclonex.conf`, the unit dir); no `systemctl`, `mountpoint`, `systemd-analyze`, or network, except `rclone listremotes` for `add --remote`. | 14 |
| D95 | **Confirmed.** Pair candidates depend on the command: sync pairs, mount pairs, unit owners (orphans included), or every pair; nothing for `add`; `unmount` does not check the mount state. | 14 |
| D96 | **Confirmed.** Only long options (plus `--help`) are offered, each once except `edit --set`/`--unset`; `ready`, `notify`, and `__complete` are never offered. | 14 |
| D97 | **Confirmed.** Values for enum options, paths for `--local`/`--cache-dir`/`--filter-from`, remotes for `--remote`; no paths after `--set KEY=`, no remote paths, no `RCLONE_ARG`. | 14 |
| D98 | **Confirmed.** After `--`, `sync`/`mount`/`log` complete file names; rclone's and journalctl's options are not completed. | 14 |
| D99 | **Confirmed.** The bash shim uses bash-completion's `_get_comp_words_by_ref -n =:`/`_filedir` when loaded, with a plain fallback; zsh uses `compadd`/`_files`; no descriptions. | 14 |
| D100 | **Confirmed.** No `rclonex completion` command and no `eval`: `install.sh` links the bash shim into the bash-completion user dir (failures only warn), prints the zsh `fpath` line, and `--uninstall` removes the link. | 14 |
| D101 | **Confirmed.** Tests drive `__complete` directly plus both shims (zsh only when installed; CI installs it), and a drift test matches each command's help options. | 14 |
