# 04 — `feature/mount-service`

Adds mounting, unmounting, systemd user services, and every feature that
depends on mount or unit state: `remove`, the extra `list` columns, the `edit`
restart warning, and the rest of the `check` checks.

This is the largest step. If the review gets too heavy, split it:
`feature/mount` (`fuse.sh`, `mount`, `unmount`, `rclone_mount_args`) and then
`feature/service` (the rest).

## Files

| File | Change |
|---|---|
| `lib/fuse.sh` | new (D5) |
| `lib/systemd.sh` | new |
| `lib/rclone.sh` | add `rclone_mount_args` |
| `cmd/mount.sh`, `cmd/unmount.sh`, `cmd/service.sh`, `cmd/remove.sh` | new |
| `cmd/list.sh`, `cmd/edit.sh`, `cmd/check.sh` | extend |
| `cmd/main.sh`, `cmd/help.sh` | route and document the new commands |
| `lib/AGENTS.md` | add `fuse.sh` to the cohesion table and the dependency line |
| `CLAUDE.md` | layout (`lib/fuse.sh`), the mock list (`mountpoint`), D5–D12 |

## `lib/fuse.sh` (D5)

Guard: `__RCLONEX_FUSE_LOADED`. Sources `log.sh`. It owns FUSE tooling and
mount-point state, nothing else.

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

## `lib/systemd.sh`

Guard: `__RCLONEX_SYSTEMD_LOADED`. Sources `log.sh`. Every `systemctl` call
uses `--user`. A non-zero status that is a normal state (from `is-enabled` or
`is-active`) is captured, never left to trip `set -e`.

| Function | Behavior |
|---|---|
| `unit_dir` | Prints `$RCLONEX_UNIT_DIR`, else `${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user` |
| `unit_name <pair>` | Prints `rclonex-<pair>.service` |
| `unit_path <pair>` | Prints the full path |
| `unit_is_managed <file>` | 0 when the first line is exactly `# Managed by rclonex` |
| `unit_escape_arg <arg>` | Prints `arg` escaped for `ExecStart`: `%` becomes `%%`, `$` becomes `$$`. If the value contains whitespace, `"`, `'`, `\` or `;`, it is wrapped in `"…"` with `\` and `"` backslash-escaped. |
| `unit_write <pair> <exec_name>` | `exec_name` is an indexed array of `ExecStart` argv. Writes the unit (below) to a dotfile temp in `unit_dir`. New unit: `mv -n`, then confirm the temp is gone (some coreutils versions exit 0 when `mv -n` skips). Existing managed unit: `mv -f`. Existing unmanaged unit: return 1. Runs `unit_daemon_reload` afterwards. |
| `unit_remove <pair>` | Refuses (returns 1) when the unit is unmanaged. Removes the file and reloads. |
| `unit_daemon_reload` | `systemctl --user daemon-reload` |
| `unit_enable_now` / `unit_disable_now` / `unit_restart <pair>` | `systemctl --user enable --now` / `disable --now` / `restart` |
| `unit_state <pair> <state_name>` | Fills an associative array with `ENABLED` (the `is-enabled` word or `-`) and `ACTIVE` (the `is-active` word or `-`) |
| `unit_is_active <pair>` | 0 when `is-active` prints `active` or `activating` |
| `unit_is_self <pair>` | 0 when `/proc/self/cgroup` ends with `/rclonex-<pair>.service` (D11) |
| `unit_list_files <files_name>` | Fills the sorted paths of `rclonex-*.service` in `unit_dir` |
| `unit_exec_start <file> <result_name>` | Sets the `ExecStart=` value as text, used by `check` |
| `unit_manager_available` | 0 when `systemctl --user show-environment` succeeds |
| `unit_manager_path <result_name>` | Sets `PATH` from `show-environment` |
| `linger_enabled` | 0 when `loginctl show-user "${USER:-$(id -un)}" --property=Linger --value` prints `yes` |

Unit body:

```ini
# Managed by rclonex
[Unit]
Description=rclonex mount: <pair>

[Service]
Type=notify
ExecStart=<escaped $RCLONEX_ROOT/rclonex> mount --foreground <pair>
Restart=on-failure
RestartSec=10s

[Install]
WantedBy=default.target
```

`RestartSec=10s` (D10): with the systemd default of 100ms, a login before the
network is up uses up the start limit (5 starts in 10s) in under a second, and
the unit then fails for good.

## `cmd/mount.sh`

`mount <pair> [--foreground]`

Validation (exit 2): one pair, and it exists and loads.

Flow:
1. rclone is available, `fuse_unmount_bin` succeeds, and the remote exists.
   Otherwise return 1.
2. Refuse (1) when the pair's unit is active and `unit_is_self` fails:
   `[pair] mounted by its service; use 'rclonex service restart|disable'`.
   The `unit_is_self` exception lets the service's own `ExecStart` pass while
   the unit is `activating` (D11).
3. Refuse (1) when `LOCAL` is already a mount point.
4. Create `LOCAL` when it is missing (D8). Refuse (1) when it is not empty.
5. `--foreground`: `exec rclone "${args[@]}"`. The PID is kept, as
   `Type=notify` requires.
6. Background: `rclone "${args[@]}" --daemon`, then confirm with
   `fuse_is_mounted` and `log_success`. Otherwise log an error and return 1.

## `cmd/unmount.sh`

`unmount <pair>`

1. Validation (2): the pair exists and loads.
2. Refuse (1) when the unit is active (point to `service disable`/`restart`).
3. If the pair is not mounted: `log_info "[pair] not mounted"`, return 0.
4. `fuse_unmount`. On failure: an error with a hint that files may still be
   open in LOCAL, return 1. Never fall back to a lazy unmount (`-z`).

## `cmd/service.sh`

`service enable|disable|status|restart [<pair>]`. `CMD` holds the action and
may be set only once.

Validation (2): one action. `enable`/`restart` need an existing pair that
loads. `disable` needs a valid ID only, so it can also clean up an orphan unit
whose pair file is gone. `status` takes an optional ID.

All actions return 1 with a clear message when `unit_manager_available` fails
(no user bus, for example over SSH without linger).

| Action | Flow |
|---|---|
| `enable` | 1. rclone is present and the remote exists. 2. An unmanaged unit at the path → refuse. 3. LOCAL is already mounted: when the unit is active, this is a re-enable (go to step 5); otherwise it is a manual mount, so refuse (`unmount first`). 4. Create LOCAL if missing, and refuse a LOCAL that is not empty. 5. `unit_write` with `("$RCLONEX_ROOT/rclonex" mount --foreground "$pair")`. 6. `unit_enable_now`. On failure, log an error with the hint `journalctl --user -u rclonex-<pair>`, return 1. 7. Linger off → warn and print `loginctl enable-linger "$USER"`. Never run it. 8. Rclone outside the manager's `PATH` (the directory of `command -v rclone` is not in `unit_manager_path`) → warn (D12). |
| `disable` | No unit → `log_info "not enabled"`, return 0. Unmanaged unit → refuse. Otherwise `unit_disable_now`, then `unit_remove`. |
| `restart` | Managed unit required. Reload the pair first, so a broken edit fails here instead of in the journal. Then `unit_restart`. |
| `status` | Prints a table to stdout: PAIR, ENABLED, ACTIVE, PAIR FILE (`ok` / `orphan`), for every `rclonex-*.service`, or only for the given pair. |

## `cmd/remove.sh` (moved from step 2, D4)

`remove <pair> [-y]`

1. Validation (2): the pair exists. A confirmation is needed, so with no
   TTY and no `-y` it exits 2.
2. Refuse (1) when the unit file exists, whether managed or not: `run
   'rclonex service disable <pair>' first`.
3. Refuse (1) when LOCAL is mounted. If the pair file does not load, warn
   that the mount state is unknown and continue: the unit check is enough
   for the service case.
4. `ask_confirm "Remove pair <pair>? Files in LOCAL and on the remote are not touched." 0`,
   unless `-y`.
5. `rm -- "$file"`, then `log_success`.

## Extensions

- **`list`** appends MOUNTED (`yes`/`no`), ENABLED and ACTIVE (the
  `unit_state` words, `-` when there is no unit). When the user manager is
  unavailable, ENABLED and ACTIVE show `?`.
- **`edit`**: after a saved change while the unit is active, warn `run
  'rclonex service restart <pair>' to apply`.
- **`check`** adds:

  | Check | Result |
  |---|---|
  | `fusermount3`/`fusermount` | OK, or FAIL when neither exists |
  | `mountpoint` | OK, or FAIL |
  | User manager | OK, or WARN (the unit checks below become SKIP) |
  | Each `rclonex-*.service` | unmanaged → WARN. Managed: the `ExecStart` executable is missing → FAIL (the repo moved: run `service enable` again). The pair file is missing → WARN orphan (`service disable <pair>`). |
  | Linger | OK when on. When off: WARN if any unit is enabled, INFO otherwise. Always print the `loginctl` hint, never run it. |
  | rclone in the manager's `PATH` | WARN when the directory is missing and any unit exists (D12) |

## Tests (`tests/test_fuse.sh`, `test_systemd.sh`, `test_mount.sh`, `test_unmount.sh`, `test_service.sh`, `test_remove.sh`)

Each item below is a test case run under the step 1 harness, which already mocks every command listed here.

Mocks: `rclone` (argv log; `--daemon` makes the `mountpoint` mock report
mounted), `mountpoint` (state file), `fusermount3` (argv log, clears the
state), `systemctl` (argv log; `is-enabled`/`is-active` answers from a state
file; `show-environment` prints a PATH), `loginctl` (Linger from an
environment variable).

- `mount a`: argv is `mount REMOTE LOCAL --vfs-cache-mode writes … --daemon`.
  The defaults come from `rclonex.conf`, and a pair value overrides them.
- `mount a --foreground`: the PID is kept. Check with a mock `rclone` that
  prints `$$` and compare it with the PID that started the command.
- `mount` refuses when the unit is active; is allowed when `unit_is_self` is
  faked through a fixture cgroup file (make the path injectable for tests);
  refuses when already mounted; refuses a non-empty LOCAL; creates a missing
  LOCAL.
- `unmount`: not mounted → 0 with no fusermount call. Mounted →
  `fusermount3 -u LOCAL`. Without fusermount3, falls back to `fusermount`.
  Refuses when the unit is active.
- `service enable a`: the unit file matches the template byte for byte.
  `ExecStart` escaping is tested with an `RCLONEX_ROOT` containing a space,
  `%` and `$`. The `systemctl` log shows `daemon-reload` and then
  `enable --now rclonex-a.service`. Linger off prints the hint and does not
  call `loginctl enable-linger`.
- An unmanaged unit at the path: `enable` and `disable` both refuse, and the
  file is unchanged.
- `service disable` on an orphan (pair file deleted) removes the unit.
- `remove`: refused while a unit exists or while mounted. With `-y` it
  deletes only the pair file. Without a TTY and without `-y`: exit 2.
- `check` reports a moved repo (bad `ExecStart`), an orphan unit, an
  unmanaged unit, and linger off, without changing anything.
