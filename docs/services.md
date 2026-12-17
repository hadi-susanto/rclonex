# Services

A service mounts a mount pair permanently: systemd starts it when you log in
and restarts it when it fails. To sync a sync pair on a timer instead, see
[Schedules](schedule.md).

```bash
rclonex service enable photos
rclonex service status
rclonex service status --porcelain
rclonex service restart photos
rclonex service disable photos
```

`rclonex service enable <pair>` writes
`~/.config/systemd/user/rclonex-<pair>.service`, then enables and starts it.
The unit holds no rclone flags. It runs `rclonex mount --foreground <pair>`,
so the pair file stays the only source of settings. The unit is
`Type=notify` and restarts on failure every 10 seconds, which also covers a
login before the network is up.

`service status` without a pair lists every rclonex service; `--porcelain`
prints them as tab-separated rows. `service disable` stops the service and
removes its unit; it keeps the unit when stopping fails, for example while
files are open in the mount.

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
- **Extra rclone flags:** a service gets no flags from the command line. Put
  them in the pair file as `RCLONE_ARG` lines; see
  [advanced features](advanced-features.md#extra-flags-on-every-run-rclone_arg).
- **Logs:** `rclonex log <pair>` (add `-f` to follow, `--last` for the
  current run); see [commands](commands.md#log). rclone logs only notices
  and errors unless the pair file has `RCLONE_ARG="--verbose"`, which also
  logs every upload and cache cleanup: more lines, no harm.
- **Ownership:** rclonex only changes unit files whose first line is
  `# Managed by rclonex`. The second line names the kind (`# Kind: mount`
  for a service, `schedule` or `notify` for schedules); a unit without it
  is a service.
- **Moving the clone** breaks the units. Run `rclonex service enable <pair>`
  again from the new location; `check` reports units whose command is
  missing.
