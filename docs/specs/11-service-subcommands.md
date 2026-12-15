# 11 — `chore/service-subcommands`

`cmd/service.sh` held four actions whose helpers have little in common, and
`schedule` is about to add a second command shaped the same way. This branch
splits `service` into one script per action (D67). Behavior is unchanged
except for the small points under "Differences".

| File | Change |
|---|---|
| `cmd/service.sh` | Router: picks the action, then `exec bash "$RCLONEX_CMD/service/<action>.sh"` with the other arguments |
| `cmd/service/enable.sh` | New: `__enable` and `__check_manager_env` |
| `cmd/service/disable.sh` | New: `__disable` |
| `cmd/service/restart.sh` | New: `__restart` |
| `cmd/service/status.sh` | New: `__status`, `__status_row`, `--porcelain` |
| `lib/pairs.sh` | `pair_require_kind <pair> <kind> <config> <purpose>`: valid ID, known, loads, right kind; logs why not and returns 2. Used by `enable` and `restart`, and next by `schedule` |
| `lib/systemd.sh` | `unit_require_manager` (logs the "Cannot reach the systemd user manager" error) and `unit_journal_hint <pair>`, used by several sub-commands |
| `cmd/AGENTS.md` | New "Sub-commands" section; a folder holds either parts or sub-commands |
| `CLAUDE.md`, `docs/specs/README.md` | Layout, doc map, row 11, D67 |

`__check_manager_env` stays in `enable.sh` while it has one user; it moves
to `lib/systemd.sh` when `schedule enable` needs it.

## Router

- The first argument before `--` that is not an option is the action.
  Options before it are passed on, so `service --porcelain status` keeps
  working.
- A second action word is refused ("Only one action is allowed"), so a pair
  named like an action goes after `--`: `service enable -- status`.
- `-h`/`--help` anywhere before `--` shows `rclonex help service`; a
  sub-command shows the same page for its own `-h`.
- No action: "Specify an action", exit 2. An unknown word before the action:
  "Unknown action", exit 2.

## Differences

- An option an action does not take is reported as `Unknown option`
  (before: `--porcelain only applies to 'service status'`). Exit 2 either
  way.
- Argument count errors name the action: `service restart takes one pair`,
  `service status takes at most one pair`.

## Tests

Every existing test in `tests/test_service.sh` passes unchanged, and:

- `test_help_forms` is extended to `-h`/`--help` before and after the
  action.
- `test_options_may_come_before_the_action`: `service --porcelain status`.
- `test_a_pair_named_like_an_action_goes_after_double_dash`.
- `test_each_action_accepts_only_its_options`.

`tests/test_pairs.sh` covers `pair_require_kind`: both kinds, the other kind
refused with its message, and invalid, unknown, and broken pairs.
