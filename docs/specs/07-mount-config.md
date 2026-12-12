# 07 — `feature/mount-config`

Makes mount settings and `rclonex.conf` editable without opening the files by
hand, and adds a volume name for mounts.

Before this step `MOUNT_*` keys could only be set by editing the pair file
(`rclonex edit` opened an editor), `rclonex.conf` had no command at all, and there was no way to name a
mount. There is no new command: `add` and `edit` grow to cover it (D39).

## Files

| File | Change |
|---|---|
| `lib/pairs.sh` | `MOUNT_VOL_NAME` key; `pair_builtin_defaults`, `pair_defaults`; `pair_read_values`; `pair_apply_changes`; `pair_validate_input`, `pair_key_prompt`; `pair_global_file`, `pair_global_template`, `pair_global_create`, `pair_global_valid [file]` |
| `lib/prompt.sh` | `ask_choice` keeps a preselected answer on Enter; new `ask_valid_text`; every prompt reads with readline |
| `lib/rclone.sh` | `--volname`/`--devname` in the mount arguments |
| `cmd/add.sh` | mount flags and the optional mount-settings prompts |
| `cmd/edit.sh`, `cmd/edit/interactive.sh` | interactive by default, `--set`, `--global`; the editor mode is dropped (D47); the interactive mode lives in a command part (`cmd/AGENTS.md`) |
| `cmd/check.sh` | fails a sync pair that has a service (D47) |
| `cmd/help.sh`, `README.md`, `CLAUDE.md` | document the behavior |
| `tests/test_pairs.sh`, `test_prompt.sh`, `test_rclone.sh`, `test_add.sh`, `test_edit.sh`, `test_mount.sh` | tests below |

## `MOUNT_VOL_NAME` (D38)

A pair-only key for mount pairs. When set, the mount gets
`--volname <name> --devname <name>`. When unset, neither flag is passed and
rclone keeps its own defaults (the device name is `remote:path`).

- `--devname` is what shows on Linux: the mount table, `df`, and `findmnt`.
- `--volname` only works on macOS and Windows. rclone accepts it on Linux and
  ignores it.
- Linux file managers (Nemo, Nautilus) label a FUSE mount by its folder name,
  so neither flag changes that label. The README says so and points to the
  folder name in `LOCAL` (for example `LOCAL=/media/OneDrive`).
- It is not a global default: one name for every mount would make them all
  look the same. `rclonex.conf` rejects it as an unknown key.
- Validation: any name; the shared control-character check applies, and an
  empty value means unset like every other key. Spaces are allowed (the mount table escapes them, and
  `lib/fuse.sh` matches mount points only, never the device name).
- `PAIR_KEYS` order: after `FILTER_FROM`, before the `MOUNT_CACHE_*` keys.
- `PAIR_MOUNT_KEYS` in `lib/pairs.sh` lists every `MOUNT_*` key; `add` and
  `edit` use it for the mount-pair-only rules.

## `lib/pairs.sh`

### `pair_builtin_defaults <values_name>` and `pair_defaults <values_name> <sources_name>`

`pair_builtin_defaults` fills the built-in value of every key. `pair_defaults`
fills two associative arrays with the value each pair key falls back to when
a pair file leaves it unset: the built-in default, overridden by
`rclonex.conf`. `sources` holds `built-in` or the `rclonex.conf` path for
each key. Interactive `edit` uses it to show what clearing a value means.
`pair_load_file` uses the same function instead of its own literal defaults,
so the two cannot drift.

### `pair_apply_changes <src> <dest> <changes_name> <keys_name>`

Writes `src` to `dest` with changes applied, for `edit` (interactive,
`--set`, and `--unset`) on both pair files and `rclonex.conf` (D43).
`changes` maps a key to its new value; an empty value removes the key.

It reads `src` line by line and writes every line to `dest`, which is a
temporary file next to the real one:

1. A `KEY=...` line whose key is in `changes` is replaced by the new
   `KEY="value"` line, or left out when the key is being removed. The key is
   then marked as done.
2. Every other line (comments, blank lines, keys that do not change) is
   copied unchanged, in the same order.
3. At the end, each key in `changes` that was not found and has a value is
   appended as a new line.

Other rules:

- Values are quoted the same way as `pair_write` (`"..."`, or `'...'` when the
  value holds `"`; a value holding both is an error).
- `keys` is `PAIR_KEYS` or `PAIR_GLOBAL_KEYS`; an unknown key is an error.
- `src` must exist. `edit --global` creates a missing `rclonex.conf` from
  the template first (`pair_global_create`, D44).
- Values are quoted the same way as `pair_write` (`"..."`, or `'...'` when the
  value holds `"`; a value holding both is an error).
- `keys` is `PAIR_KEYS` or `PAIR_GLOBAL_KEYS`; an unknown key is an error.

It never touches the real file: `edit` validates `dest` and then moves it
into place (D2).

### `rclonex.conf`

- `pair_global_file` prints `$(pair_config_dir)/rclonex.conf`, replacing the
  path that is built inline today.
- `pair_global_valid [file]` validates `file` (default: `pair_global_file`),
  so `edit --global` can check its temporary copy.
- `pair_global_template` prints the commented content a new `rclonex.conf`
  starts from: every global key commented out with its built-in default.
- `pair_global_create` writes that template to `rclonex.conf` when the file
  is missing (temp file, then `ln`, so it never overwrites). The template and
  path functions stay free of side effects, so the read-only `check` never
  creates the file.

### Input helpers shared by `add` and `edit`

- `pair_read_values <file> <values_name> <keys_name>` parses a file as
  written (no defaults, no expansion).
- `pair_validate_input <key> <value>` checks a typed value: empty is valid
  (unset) except for `REMOTE` and `LOCAL`, and path values are expanded
  before `pair_validate_value`.
- `pair_key_prompt <key> [fallback] [origin]` prints the question for a key,
  such as `Cache max size (empty = 5G, rclonex.conf)`.

The prompting itself stays in each command, because `prompt.sh` holds no
pair logic and no other library may source it.

## `lib/prompt.sh`

- `ask_choice` with a result variable that already holds one of the items
  marks it as `(current)` and returns it on Enter. Otherwise it behaves as
  today, so existing callers are unchanged.
- `ask_valid_text <prompt> <initial> <result_name> <validator> [arg...]`
  asks with `ask_text` until `validator arg... answer` accepts the answer,
  for example `pair_validate_input MOUNT_CACHE_DIR`. An empty answer is
  passed to the validator too, so the caller decides whether empty is
  allowed. Every attempt starts from the initial text again. `add`'s private
  `__ask_value` loop moves here.
- `ask_confirm` and `ask_choice` read with `read -e` like `ask_text`.
  Switching between plain `read` (canonical mode) and readline (raw mode)
  loses typed-ahead or pasted input, so every prompt uses readline.

## `lib/rclone.sh`

The mount arguments become:

```
mount REMOTE LOCAL --vfs-cache-mode M --cache-dir D
      --vfs-cache-max-size S --vfs-cache-max-age A
      [--volname V --devname V] [--filter-from F]
```

## `add`

```
rclonex add <pair> [-r R] [-l L] [-s M] [-f F]
                   [--vol-name N] [--cache-mode M] [--cache-dir D]
                   [--cache-max-size S] [--cache-max-age A]
```

- The mount flags (long only) set `MOUNT_VOL_NAME` and `MOUNT_CACHE_*`, and
  are validated like the other flags (exit 2).
- Mount flags and a sync mode are mutually exclusive (D40). A mount flag is
  accepted only without `-s` or with `-s none`, and the pair becomes a mount
  pair, so the sync-mode prompt is skipped. A mount flag with
  `-s push|pull|bisync` is a usage error (exit 2).
- On a terminal, after the sync-mode prompt and only for a mount pair with no
  mount flag given: `Customize mount settings? [y/N]`. On yes, it asks for
  each mount key with an empty initial value and the fallback in the label,
  for example `Cache mode (empty = writes, built-in)`. An empty answer leaves
  the key out of the file, so a later `rclonex.conf` change still applies
  (D41).
- Without a terminal nothing is prompted, and the mount keys are simply the
  ones given.

## `edit`

```
rclonex edit <pair>                      # interactive (default)
rclonex edit <pair> [--set KEY=VALUE]... [--unset KEY]...   # scripted
rclonex edit -g|--global [--set KEY=VALUE]... [--unset KEY]...
```

`--set` and `--unset` may be repeated and mixed, and a key named twice (in either flag) is a usage error.
`-g`/`--global` takes no pair (exit 2).

### Interactive (D42)

Needs a terminal on stdin (exit 2 otherwise, pointing to `--set`/`--unset`). It asks
for every key in order, with the pair file's own value typed in (readline
initial text):

| Key | Prompt | Empty |
|---|---|---|
| `REMOTE`, `LOCAL` | text, validated | not allowed, asks again |
| `SYNC_MODE` | `ask_choice none push pull bisync`, current preselected | — (`none` means unset) |
| `FILTER_FROM` | text, validated | unsets (falls back to `rclonex.conf`, if any) |
| `MOUNT_VOL_NAME` | text | unsets (rclone's default name) |
| `MOUNT_CACHE_MODE` | `ask_choice default off minimal writes full`, `default` shows the fallback | `default` unsets |
| `MOUNT_CACHE_DIR`, `MOUNT_CACHE_MAX_SIZE`, `MOUNT_CACHE_MAX_AGE` | text, validated | unsets |

- Enter keeps a value, editing changes it, and clearing the line unsets it
  (D41). Labels show the fallback from `pair_defaults`, for example
  `Cache dir (empty = /home/u/.cache/rclone, built-in)`.
- `MOUNT_*` keys are asked only when the chosen mode is `none`. Choosing a
  sync mode removes the pair's `MOUNT_*` keys and lists them in the summary.
- The guard from D15 still applies: choosing a sync mode for a pair that has
  a unit is refused on the spot, and the mode is asked again.
- Ctrl-D cancels only on an empty line (readline); on a prefilled line it
  deletes a character. Ctrl-C always works, and the EXIT trap removes the
  temporary copy.
- At the end it prints the changes (`KEY: old -> new`, `KEY: old -> (unset)`)
  and asks `Save? [Y/n]`. With no changes it logs `No changes` and exits 0.
  On no, nothing is written (exit 1, `Changes discarded`).
- The file is written with `pair_apply_changes`, validated with
  `pair_load_file`, and moved into place. Comments in the file survive.

### No editor mode (D47)

The editor mode (`-e`/`--editor`, `$VISUAL`, `$EDITOR`, `nano`, `vi`) is
dropped. To change comments or edit freely, the user opens the file in any
editor and runs `rclonex check <pair>`. An invalid file makes `edit` stop
with `Fix <file> by hand, then run 'rclonex check <pair>'`. `check` also
fails a sync pair that has a managed unit, the state `edit` refuses (D15)
and a hand edit can create.

### `--set KEY=VALUE` and `--unset KEY`

No terminal needed. `KEY` must be a pair key (`--global`: a global key).
`--unset KEY` removes the key so it falls back (D41). `--set KEY=` with an
empty value does the same, following the "empty means unset" rule. Path
values are written as given; `~/` and `$HOME/` are expanded when the file is
read, as everywhere else.

- Unsetting `REMOTE` or `LOCAL` is refused (required keys).
- Setting a `MOUNT_*` key on a sync pair, or on a pair that becomes one in
  the same call, is refused (exit 2): mount settings only apply to mount
  pairs (D13).
- `--set SYNC_MODE=none` is the same as `--unset SYNC_MODE`. The D15 guard
  applies (exit 1).
- A value equal to the current one is no change, so its line keeps its
  quoting. When nothing changes, `edit` logs `No changes` and exits 0.
- A pair file that does not parse is refused (exit 1) with a hint to use
  `-e`.
- The result goes through the same apply, validate, move steps as the
  interactive mode. An invalid result changes nothing (exit 1, errors
  logged).

### `--global` (D44)

Edits `rclonex.conf`, which holds `FILTER_FROM` and the `MOUNT_CACHE_*` keys.

- Interactive: those keys only, with the same rules; the fallback in the
  labels is the built-in default. There is no `SYNC_MODE` or `MOUNT_VOL_NAME`.
- A missing file is created from the commented template (every key commented
  out with its built-in default) as soon as the options are valid, before
  any prompt. It is kept even when the edit is cancelled or changes nothing:
  it sets no default, and it shows which keys can be set by hand (D47). A
  usage error creates nothing.
- Validation uses `pair_global_valid <tmp>`.
- Unsetting the last key leaves the file with only its comments; it is never
  deleted.

### After saving

- A pair: the existing warning when its service is active
  (`run 'rclonex service restart <pair>'`).
- `--global`: one warning listing every pair with an active service, since
  the change may affect them all, and telling the user to run
  `rclonex service restart <pair>` for each (D45). Nothing is restarted
  automatically, because a restart unmounts.

## Decisions

| # | Decision |
|---|---|
| D38 | **Confirmed.** `MOUNT_VOL_NAME` passes both `--volname` and `--devname`. On Linux only `--devname` has an effect (the mount table); file managers show the folder name. Pair-only, not a global default. |
| D39 | **Confirmed.** No `configure` command: `add` and `edit` cover mount settings, and `edit --global` covers `rclonex.conf`. |
| D40 | **Confirmed.** Mount flags and a sync mode are mutually exclusive on `add`: a mount flag is accepted only without `-s` or with `-s none`, and makes a mount pair; with `-s push\|pull\|bisync` it is a usage error. |
| D41 | **Confirmed.** An empty value unsets a key, so it falls back to `rclonex.conf` or the built-in default. `add` leaves unanswered keys out of the file for the same reason. |
| D42 | **Confirmed.** `edit` is interactive by default, and `--set KEY=VALUE` / `--unset KEY` are the scripted forms (`--set KEY=` with an empty value also unsets). The `-e`/`--editor` mode first planned here was dropped (D47). |
| D43 | **Confirmed.** Interactive `edit`, `--set`, and `--unset` change files line by line (`pair_apply_changes`): matching key lines are replaced or dropped, every other line is copied as is into a temp file, missing keys are appended, and the temp file replaces the original only after it validates. Comments and order survive. |
| D44 | **Confirmed.** `edit --global` edits `rclonex.conf` with the same modes. A missing file is created from a commented template that sets nothing, even when the edit is cancelled or changes nothing. |
| D45 | **Confirmed.** Saving `rclonex.conf` warns once, listing every pair whose service is active and telling the user to run `service restart`; it never restarts anything. |
| D46 | **Confirmed.** `MOUNT_*` keys already present in a sync pair's file stay valid (ignored, as today), so existing files keep loading. Only new edits refuse them. |
| D47 | **Confirmed.** No editor mode: `edit -e` is dropped. The interactive edit and `--set`/`--unset` cover every key, and editing the file by hand gives the same result, so `-e` was overhead. Hand edits are checked afterwards with `rclonex check`, which also fails a sync pair that has a service (the D15 case `edit` refuses). |

## Tests

- `test_pairs.sh`: `MOUNT_VOL_NAME` accepted in a pair and rejected in
  `rclonex.conf`; `pair_defaults` with and without `rclonex.conf`;
  `pair_apply_changes` replaces in place, appends, removes, keeps comments and
  blank lines, quotes a value holding `"`, refuses one holding both quotes,
  refuses an unknown key, and starts a missing file with the header;
  `pair_global_valid <file>`.
- `test_prompt.sh`: `ask_choice` with a preselected item on Enter, and
  unchanged without one; `ask_valid_text` asks again until the validator
  accepts.
- `test_rclone.sh`: the mount arguments with and without `MOUNT_VOL_NAME`
  (a name with a space stays one argument).
- `test_mount.sh`: the mock call log has `--volname N --devname N`.
- `test_add.sh`: each mount flag written; a mount flag with `-s push` exits
  2; a mount flag with `-s none` is accepted; a mount flag skips the
  sync-mode prompt; the mount-settings prompt on
  yes (empty answers not written) and on no.
- `test_edit.sh`: interactive: keep all (`No changes`), change one, clear one
  (unset), switch to a sync mode (mount keys removed), the D15 guard, decline
  `Save?`, comments survive, no terminal exits 2, an invalid file points to
  `check`, `-e` is an unknown option. `--set`/`--unset`: set, `--unset`, `--set KEY=`, unknown key,
  `--unset REMOTE`, a mount key on a sync pair, the same key in `--set` and
  `--unset`, invalid value leaves the file unchanged. `--global`: interactive
  from the template, the template created on a no-op and not on a usage
  error, `--set`/`--unset`, the active-service warning.
- `test_pairs.sh`: `pair_global_create` writes the template once, leaves an
  existing file alone, and fails when the directory cannot be made.
- `test_check.sh`: a sync pair with a managed unit fails; an unmanaged unit
  does not.
