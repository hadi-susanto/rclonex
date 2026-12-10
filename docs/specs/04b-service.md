# 04b — `feature/service`

Adds systemd user services and every feature that depends on unit state:
`lib/systemd.sh`, `service`, `remove`, the service guards in `mount` and
`unmount`, the `list` ENABLED/ACTIVE columns, the `edit` restart warning,
and the unit, linger and `PATH` checks in `check`. Builds on 04a.

## Files

| File | Change |
|---|---|
| `lib/systemd.sh` | new |
| `cmd/service.sh`, `cmd/remove.sh` | new |
| `lib/table.sh` | new: the table renderer moved out of `list.sh`, shared with `service status` |
| `lib/fuse.sh` | add `fuse_prepare_mount_point` (create a missing LOCAL, refuse a non-empty one), shared by `mount` and `service enable` |
| `cmd/mount.sh`, `cmd/unmount.sh` | add the service guards (D11) |
| `cmd/list.sh`, `cmd/edit.sh`, `cmd/check.sh` | extend |
| `cmd/main.sh`, `cmd/help.sh` | route and document `service`, `remove` |
| `CLAUDE.md` | D10–D12, D14–D18, unit writing with `ln`, `RCLONEX_CGROUP_FILE` |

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
| `unit_write <pair> <exec_name> [<changed_name>]` | `exec_name` is an indexed array of `ExecStart` argv. Builds the unit (below). Existing unmanaged unit: return 1. Existing managed unit with the same content: nothing is written and no reload runs (D14). Otherwise it writes a dotfile temp in `unit_dir`: a new unit is `ln`ed into place and the temp removed (`ln` fails when the target exists, so the write is atomic and never overwrites, same as `pair_write`); a changed managed unit is replaced with `mv -f`. Runs `unit_daemon_reload` after a write. The optional `changed_name` variable is set to `1` when the file was written, `0` otherwise. |
| `unit_remove <pair>` | Refuses (returns 1) when the unit is unmanaged. Removes the file and reloads. |
| `unit_daemon_reload` | `systemctl --user daemon-reload` |
| `unit_enable_now` / `unit_disable_now` / `unit_restart <pair>` | `systemctl --user enable --now` / `disable --now` / `restart` |
| `unit_state <pair> <state_name>` | Fills an associative array with `ENABLED` (the `is-enabled` word or `-`) and `ACTIVE` (the `is-active` word or `-`) |
| `unit_is_active <pair>` | 0 when `is-active` prints `active` or `activating` |
| `unit_is_self <pair>` | 0 when the cgroup file ends with `/rclonex-<pair>.service` (D11). The file is `${RCLONEX_CGROUP_FILE:-/proc/self/cgroup}`. |
| `unit_list_files <files_name>` | Fills the sorted paths of `rclonex-*.service` in `unit_dir` |
| `unit_exec_path <file> <result_name>` | Sets the executable of the `ExecStart=` line, with the quoting and `%%`/`$$` escapes undone, used by `check` |
| `unit_pair_name <file>` | Prints the pair ID from `rclonex-<pair>.service` |
| `unit_manager_available` | 0 when `systemctl --user show-environment` succeeds |
| `unit_manager_env <name> <result_name>` | Sets the value of one variable from `show-environment` (empty when unset). Returns 1 when the manager is unavailable. Used for `PATH` (D12) and `RCLONE_CONFIG` (D18). |
| `linger_enabled` | 0 when `loginctl show-user "${USER:-$(id -un)}" --property=Linger --value` prints `yes` |

`RCLONEX_CGROUP_FILE` is a path override like `RCLONEX_CONFIG_DIR` and
`RCLONEX_UNIT_DIR`, for tests only. A child process (the command under test)
cannot see a library variable set by the test, so an environment variable is
the only way in. It changes no behavior switch, only which file is read.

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

`RestartSec=10s` (D10) is hard-coded for now; a CLI option may make it
configurable later. With the systemd default of 100ms, a start before the
network is up (at login, or at boot with linger) uses up the start limit
(5 starts in 10s) in under a second, and the unit then fails for good. With
10s, five attempts take about 50s, so the limit is never hit and the unit
keeps retrying until the network is up. A user unit cannot wait for
`network-online.target`, which belongs to the system manager.

## Service guards in `mount` and `unmount` (D11)

- `mount`: before the mount-point check, refuse (1) when the pair's unit is
  active and `unit_is_self` fails:
  `[pair] mounted by its service; use 'rclonex service restart|disable'`.
  The unit's own `ExecStart` runs `mount --foreground <pair>` while the unit
  is `activating` (`Type=notify`), so without the `unit_is_self` exception
  the service would refuse itself.
- `unmount`: refuse (1) when the unit is active (point to `service
  disable`/`restart`).

## `cmd/service.sh`

`service enable|disable|status|restart [<pair>] [--porcelain]`. `CMD` holds the action and
may be set only once.

Validation (2): one action. `enable`/`restart` need an existing pair that
loads; `enable` also needs a mount pair (D13). `disable` needs a valid ID
only, so it can also clean up an orphan unit whose pair file is gone.
`status` takes an optional ID and `--porcelain` (D17); `--porcelain` with
another action is a usage error.

All actions return 1 with a clear message when `unit_manager_available` fails
(no user bus, for example over SSH without linger).

| Action | Flow |
|---|---|
| `enable` | 1. rclone is present and the remote exists. 2. An unmanaged unit at the path → refuse. 3. LOCAL is already mounted: when the unit is active, this is a re-enable (go to step 5); otherwise it is a manual mount, so refuse (`unmount first`). 4. Create LOCAL if missing, and refuse a LOCAL that is not empty. 5. `unit_write` with `("$RCLONEX_ROOT/rclonex" mount --foreground "$pair")`. When the unit was rewritten while active, warn `run 'rclonex service restart <pair>' to apply`; never restart automatically, because a restart unmounts (D14). 6. `unit_enable_now`. On failure, log an error with the hint `journalctl --user -u rclonex-<pair>`, return 1. 7. Linger off → warn and print `loginctl enable-linger "$USER"`. Never run it. 8. Rclone outside the manager's `PATH` (the directory of `command -v rclone` is not in the manager's `PATH`) → warn (D12). 9. `RCLONE_CONFIG` set in the current environment but different or unset in the manager's → warn that the service will not see it (D18). |
| `disable` | No unit → `log_info "not enabled"`, return 0. Unmanaged unit → refuse. Otherwise `unit_disable_now`, then `unit_remove`. When `disable --now` fails (for example the unmount on stop fails because files are open), keep the unit file, log an error with the `journalctl --user -u rclonex-<pair>` hint, and return 1 (D16). |
| `restart` | Managed unit required. Reload the pair first, so a broken edit fails here instead of in the journal. Then `unit_restart`. |
| `status` | Prints a table to stdout: PAIR, ENABLED, ACTIVE, PAIR FILE (`ok` / `orphan` / `invalid`), MANAGED (`yes` / `no`), for every `rclonex-*.service`, or only for the given pair. `--porcelain`: the same columns tab-separated, no header, no colors (D17). |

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

- **`list`** appends ENABLED and ACTIVE (the `unit_state` words, `-` when
  there is no unit). When the user manager is unavailable, they show `?`.
- **`edit`**:
  - Refuses to save (the copy is discarded like any invalid edit, with the
    "Edit again?" choice) when the change adds `SYNC_MODE` while the pair has
    a unit: `run 'rclonex service disable <pair>' first` (D15). A mount pair
    with a unit would otherwise become a sync pair that its own service
    refuses to mount, and the unit would fail on every restart.
  - After a saved change while the unit is active, warn `run 'rclonex
    service restart <pair>' to apply`.
- **`check`** adds:

  | Check | Result |
  |---|---|
  | User manager | OK. When unreachable: WARN if units exist (their state and the linger/environment checks are skipped), INFO otherwise. |
  | Each `rclonex-*.service` | unmanaged → WARN. Managed: OK with the enabled/active words, or FAIL when the `ExecStart` executable is missing (the repo moved: run `service enable` again). The pair file is missing → WARN orphan (`service disable <pair>`). These file checks run even without the user manager. |
  | Linger | OK when on. When off: WARN if any unit is enabled, INFO otherwise. Always print the `loginctl` hint, never run it. |
  | rclone in the manager's `PATH` | WARN when the directory is missing and any unit exists (D12) |
  | `RCLONE_CONFIG` | WARN when it is set in the current environment, differs in the manager's, and any unit exists (D18) |

## Tests (`tests/test_systemd.sh`, `test_service.sh`, `test_remove.sh`, plus `test_mount.sh`, `test_unmount.sh`, `test_list.sh`, `test_edit.sh`, `test_check.sh`)

Mocks through `mock_reply`: `systemctl.is-enabled`, `systemctl.is-active`,
`systemctl.show-environment` (prints `PATH=…`), `loginctl` (prints the
Linger value).

- `service enable a`: the unit file matches the template byte for byte.
  `ExecStart` escaping is tested with an `RCLONEX_ROOT` containing a space,
  `%` and `$`. The `systemctl` log shows `daemon-reload` and then
  `enable --now rclonex-a.service`. Linger off prints the hint and does not
  call `loginctl enable-linger`. A sync pair is refused (2).
- An unmanaged unit at the path: `enable` and `disable` both refuse, and the
  file is unchanged.
- `service disable` on an orphan (pair file deleted) removes the unit. A
  failing `disable --now` keeps the unit file and exits 1 (D16).
- Re-enabling an active pair with an unchanged unit writes nothing and runs
  no `daemon-reload`; with a changed unit it rewrites, warns to restart, and
  never calls `restart` (D14).
- `service status --porcelain` prints tab-separated rows (D17).
- `edit` refuses to add `SYNC_MODE` while a unit exists (D15).
- `RCLONE_CONFIG` set in the test environment but not in the mocked
  `show-environment` warns in `enable` and `check` (D18).
- `mount` refuses when the unit is active, and is allowed when
  `RCLONEX_CGROUP_FILE` points to a fixture ending in
  `/rclonex-<pair>.service`. `unmount` refuses when the unit is active.
- `remove`: refused while a unit exists or while mounted. With `-y` it
  deletes only the pair file. Without a TTY and without `-y`: exit 2.
- `check` reports a moved repo (bad `ExecStart`), an orphan unit, an
  unmanaged unit, and linger off, without changing anything.
