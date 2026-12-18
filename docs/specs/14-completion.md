# 14 — `feature/completion`

Adds Tab completion for bash and zsh: commands, actions, options, option
values, and pair IDs filtered by what the command accepts.

```text
$ rclonex sy<TAB>                  → sync
$ rclonex sync <TAB>               → docs  notes            (sync pairs only)
$ rclonex mount <TAB>              → onedrive  photos       (mount pairs only)
$ rclonex service <TAB>            → disable  enable  restart  status
$ rclonex schedule disable <TAB>   → docs                   (pairs with a timer)
$ rclonex add x --sync-mode <TAB>  → bisync  copy-pull  copy-push  ...
$ rclonex edit docs --set SY<TAB>  → SYNC_MODE=
```

It follows the pattern of mint-provisioner's `completion/mp.bash` and
`completion/_mp` (D92). A hidden command, `rclonex __complete <words>...`,
works out the candidates in Bash, where the pair and unit libraries are.
Each shell gets a thin shim file that passes it the words and hands the
result to the shell. The shims are linked or added to `fpath` from the
clone, so they update with `git pull` and nothing runs at shell startup
(D100).

## Files

| File | Change |
|---|---|
| `cmd/complete.sh` | New hidden command: the completion logic (D93–D98) |
| `cmd/main.sh` | Route `__complete`; not listed by `help` |
| `lib/schedule.sh` | New `schedule_shorthands <result_name>` from the existing minute/hour lists |
| `completion/rclonex.bash` | New bash shim (D99) |
| `completion/_rclonex` | New zsh shim (D99) |
| `install.sh` | Link the bash shim, print the zsh line, remove the link on `--uninstall` (D100) |
| `.github/workflows/ci.yml` | ShellCheck `completion/rclonex.bash`; install `zsh` for the zsh tests (D101) |
| `docs/completion.md` | New user page (D66) |
| `README.md` | Install section mentions completion; link to `docs/completion.md` |
| `CLAUDE.md` | Layout (`completion/`, `cmd/complete.sh`), doc map, `install.sh` section |
| `docs/specs/README.md` | Row 14 and the decisions |
| `tests/lib/harness.sh`, `tests/AGENTS.md` | Sandbox unsets `BASH_COMPLETION_USER_DIR` and points `RCLONEX_BASH_COMPLETION_FILE` at an empty file |
| `tests/test_complete.sh`, `tests/test_install.sh` | Below |

## How it works (D92)

```text
TAB ─► shim (_rclonex) ─► rclonex __complete <word1> ... <current word>
                              │  reads pairs.d, rclonex.conf, unit dir
                              ▼
       shim ◄── one candidate per line, or a @files/@dirs directive
        │
        ▼
   compgen/compadd filter by the current word → shown to the user
```

- The words are everything after `rclonex` up to and including the word
  under the cursor (possibly empty). The last word is the prefix being
  completed; the earlier ones are the context.
- `cmd/main.sh` routes `__complete` to `cmd/complete.sh` with `exec bash`,
  like every command. It is not in `help`, `help __complete` is an unknown
  topic, and it is never offered as a candidate.
- `cmd/complete.sh` has `main` and strict mode, but no `-h` and no
  `__validate_options`: every argument is a word to complete, `-h`
  included. This is the one exception to `cmd/AGENTS.md`'s parse → help →
  validate flow, noted in the script's header comment.

## Output protocol (D93)

- One candidate per line on stdout, unfiltered by the current word or
  pre-filtered; the shim filters again either way.
- A first line of `@files` or `@dirs` is a directive: the shell completes
  file or directory names itself (spaces, `~/`, quoting), and no other line
  follows. Candidates never start with `@` (pair IDs, options, keys, and
  values cannot).
- A candidate ending in `=` or `:` (`SYNC_MODE=`, `onedrive:`) gets no
  trailing space, so the user can keep typing.
- `__complete` always exits 0. It redirects its own stderr to `/dev/null`
  first, so a broken pair file or a library warning never prints into the
  prompt line; a broken file only drops that pair from the candidates.
- Nothing is cached between calls. Sourcing every library it needs costs
  about 10 ms; the target is under 50 ms per Tab with 20 pairs.

## What it reads (D94)

Only files: `pairs.d/*.conf` (through `pair_list` and `pair_read_values`),
`rclonex.conf`, and the unit directory (`unit_list_files`, `unit_kind`,
`unit_pair_name`). It honors `RCLONEX_CONFIG_DIR`, `RCLONEX_UNIT_DIR`, and
`XDG_*` like every command.

It never runs `systemctl`, `mountpoint`, `fusermount`, `systemd-analyze`,
`journalctl`, `loginctl`, or anything that touches the network. The one
exception is the value of `-r`/`--remote` on `add`, which runs
`rclone listremotes` (it reads the local rclone config; about 50–100 ms,
only for that one value). When rclone is missing, it offers nothing.

## Grammar

### Command position

| Words so far | Candidates |
|---|---|
| `rclonex <cur>` | `add check edit help list log mount remove schedule service sync unmount` |
| `rclonex -<cur>` | `--help` |
| `rclonex help <cur>` | the command names, once |
| unknown command | nothing |

### Options (D96)

- When the current word starts with `-`, the candidates are the command's
  long options plus `--help`. Short forms (`-y`, `-r`, ...) are accepted by
  the commands but never offered, which keeps the list short.
- An option already given is not offered again, except the repeatable
  `--set` and `--unset` of `edit`. A short form counts as its long form
  (`-y` hides `--yes`).
- After a `--` among the earlier words, `sync`, `mount`, and `log` complete
  file names (`@files`, D98): the rest belongs to rclone or journalctl.
  Other commands offer nothing there.
- Hidden or unit-only words are never offered: `__complete`,
  `schedule ready`, `schedule notify`, and the `help` word after a command
  (`rclonex sync help`).

### Pairs by context (D95)

The positional pair slot offers only pairs the command can act on. A
single-pair command offers nothing once its pair is given; `sync` keeps
offering the sync pairs not already listed.

| Command | Pair candidates | Source |
|---|---|---|
| `sync` | sync pairs (`SYNC_MODE` set) | pair files |
| `schedule enable` | sync pairs | pair files |
| `mount`, `unmount`, `service enable` | mount pairs (no `SYNC_MODE`) | pair files |
| `service disable\|restart\|status` | pairs with a mount unit, orphans included | `unit_list_files ... mount` |
| `schedule disable\|restart\|status` | pairs with a timer, orphans included | `unit_list_files ... schedule` |
| `edit`, `remove`, `check` | every pair | `pair_list` |
| `log` | every pair plus every pair that only has a unit | `pair_list` + `unit_list_files` |
| `add` | nothing (a new name) | — |
| `list`, `edit --global` | nothing | — |

- "Sync pair" and "mount pair" need each file's `SYNC_MODE`, so these
  contexts parse the pair files. A file that does not parse is left out of
  them. "Every pair" is `pair_list`, which does not parse: a broken file
  stays on offer for `edit`, `remove`, `check`, and `log`, which help fix
  it.
- `unmount` offers every mount pair, not only the mounted ones: checking
  needs `mountpoint` or a mount-table lookup per pair, and `unmount` on a
  pair that is not mounted is harmless.
- Orphan units (a unit without a pair file) are offered by `service` and
  `schedule`, because `disable` is how they get cleaned up.

### `service` and `schedule`

The first word that is not an option is the action:
`enable disable restart status`. Before the action, only `--help` is
offered for a `-` word. After it, the action's own options:

| Action | Options | Values |
|---|---|---|
| `service enable\|disable\|restart` | — | — |
| `service status` | `--porcelain` | — |
| `schedule enable` | `--schedule`, `--on-ac-power`, `--random-delay`, `--yes` | `--schedule`: shorthands |
| `schedule disable\|restart` | — | — |
| `schedule status` | `--porcelain` | — |

### Option values (D97)

| Command | Option | Candidates |
|---|---|---|
| `add` | `-r`, `--remote` | `rclone listremotes` (`name:`, no trailing space) |
| `add` | `-l`, `--local`, `--cache-dir` | `@dirs` |
| `add` | `-f`, `--filter-from` | `@files` |
| `add` | `-s`, `--sync-mode` | `PAIR_SYNC_MODES` and `none` |
| `add` | `--cache-mode` | `off minimal writes full` |
| `add`, `schedule enable` | `--schedule` | `schedule_shorthands`: `1m`…`30m`, `1h`…`12h`, `1d` |
| `add` | `--vol-name`, `--cache-max-size`, `--cache-max-age`, `--random-delay` | nothing (free text) |
| `edit` | `--set` | `KEY=` for each key (below) |
| `edit` | `--set KEY=` | enum keys only: `SYNC_MODE` → modes, `MOUNT_CACHE_MODE` → cache modes, `SCHEDULE_AC_POWER` → `true false`, `SCHEDULE` → shorthands; other keys nothing |
| `edit` | `--unset` | keys set in the file (`pair_file_keys`, or `rclonex.conf`'s keys with `--global`) |
| `log` | `-n`, `--lines` | `all` |
| `log` | `--since` | `today yesterday` |

- `edit`'s keys come from `PAIR_KEYS` for a pair and `PAIR_GLOBAL_KEYS`
  with `-g`/`--global` anywhere among the words. `RCLONE_ARG` is never
  offered (`--set`/`--unset RCLONE_ARG` exit 2, D60). Before the pair or
  `--global` is known, `--set` offers `PAIR_KEYS` and `--unset` offers
  them too.
- Path keys after `--set KEY=` (`LOCAL`, `FILTER_FROM`, `MOUNT_CACHE_DIR`)
  get no path completion: a directive cannot complete the part after `=`
  in both shells. Use `add -l` or the interactive `edit` for paths.
- The remote's path after `name:` is not completed: that needs
  `rclone lsf`, which is network access.

## Shims (D99)

Both live in `completion/` in the clone, like mint-provisioner. Each only
calls `__complete` and applies the result; no word lists live in them.

### Bash: `completion/rclonex.bash`

```bash
_rclonex() {
    local cur words cword
    # 1. Words: _get_comp_words_by_ref -n =: when bash-completion is
    #    loaded (keeps KEY=VALUE and remote: as one word), else
    #    COMP_WORDS/COMP_CWORD.
    # 2. output="$(command rclonex __complete "${words[@]:1:cword}" 2>/dev/null)" || return 0
    # 3. @dirs  → _filedir -d (fallback: compopt -o filenames; compgen -d)
    #    @files → _filedir    (fallback: compopt -o filenames; compgen -f)
    #    else   → COMPREPLY from compgen -W with IFS=$'\n'
    # 4. A single match ending in = or : → compopt -o nospace.
    # 5. Strip the text up to the last = or : of cur from each match,
    #    because readline only replaces the part after it.
}

complete -F _rclonex rclonex
```

- Bash splits words at `=` and `:` (`COMP_WORDBREAKS`), so
  `--set SYNC_MODE=bi` arrives as three words without step 1.
  bash-completion's `_get_comp_words_by_ref` rebuilds them from
  `COMP_LINE`. Without bash-completion (the file sourced from `.bashrc` by
  hand), the fallback still completes commands, pairs, options, and paths;
  only values after `=` or `:` may be off.
- It must pass `shellcheck -x` and work under `set -u` in the user's shell
  (no unbound `COMPREPLY`/`words`).

### Zsh: `completion/_rclonex`

```zsh
#compdef rclonex
local -a lines plain nospace

lines=("${(@f)$(command rclonex __complete "${(@)words[2,CURRENT]}" 2>/dev/null)}")
lines=(${lines:#})

case "${lines[1]-}" in
    @dirs)  _files -/; return ;;
    @files) _files; return ;;
esac

nospace=(${(M)lines:#*[=:]})
plain=(${lines:#*[=:]})
compadd -a plain
compadd -S '' -a nospace
```

Zsh does not split at `=` or `:`, so no word rebuilding is needed.

Both shims run `command rclonex`, the one on `PATH`, never the typed
command word: completion is also registered for `./rclonex` and other
paths ending in `rclonex`, and Tab there must not run a file from an
untrusted directory before the user presses Enter.
Descriptions (`_describe`) are out of scope for now.

## Install (D100)

There is no `rclonex completion bash|zsh` command and no `eval` at shell
startup: the shims are files in the clone.

- **Bash.** `install.sh` links `<clone>/completion/rclonex.bash` to
  `${BASH_COMPLETION_USER_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/bash-completion}/completions/rclonex`,
  the directory bash-completion v2 lazy-loads from on the first Tab. It
  creates the directory when missing. The rules match the main link: a
  link already pointing to this clone is kept; another file or link is
  replaced only with `--force`.
- A failure here (an existing file without `--force`, a directory in the
  way, `mkdir` failing) is a warning, not an install failure: completion is
  optional.
- When `/usr/share/bash-completion/bash_completion` is missing, it warns
  that completion needs the `bash-completion` package, or
  `source <clone>/completion/rclonex.bash` in `~/.bashrc`.
- **Zsh.** It prints one INFO line, for every install (no shell detection,
  like D23):
  `zsh: add fpath=(<clone>/completion $fpath) before compinit in ~/.zshrc`.
  It never edits rc files.
- **Uninstall.** `--uninstall` removes the completion link only when it
  points to `completion/rclonex.bash` inside an rclonex clone (D32's rule).
  Otherwise it leaves it and says so. It reminds zsh users to remove the
  `fpath` line.

## Docs

`docs/completion.md`: what is completed (the pair-by-context table in
short), bash setup (automatic with `install.sh`; manual `ln -s` or
`source` line; the `bash-completion` package), zsh setup (`fpath` before
`compinit`, `rm ~/.zcompdump*` when a new completion does not show), and
that the remote path after `name:` and paths after `--set KEY=` are not
completed. `README.md` gets one line in the install section and the link.

## Out of scope

- Fish and other shells.
- Descriptions next to candidates (zsh `_describe`).
- Completing the remote path after `name:` (`rclone lsf` is network).
- Delegating rclone or journalctl options after `--` to their own
  completion.
- A `rclonex completion` print command (D100).

## Decisions

Numbered after D91 (13).

| # | Decision | Status |
|---|---|---|
| D92 | Completion for bash and zsh. A hidden `rclonex __complete <words>...` (`cmd/complete.sh`) computes the candidates; `completion/rclonex.bash` and `completion/_rclonex` only pass the words and apply the result, like mint-provisioner's `mp __complete`. `__complete` is not in `help` and skips the help/validate flow | Confirmed |
| D93 | Output: one candidate per line; a first line `@files`/`@dirs` is a directive for the shell's own path completion; candidates ending in `=` or `:` get no trailing space; always exit 0 with stderr silenced | Confirmed |
| D94 | `__complete` reads only files (pairs.d, `rclonex.conf`, the unit dir). No `systemctl`, `mountpoint`, `systemd-analyze`, or network; the one exception is `rclone listremotes` for `add --remote` | Confirmed |
| D95 | Pair candidates are filtered by context: sync pairs for `sync`/`schedule enable`; mount pairs for `mount`/`unmount`/`service enable`; unit owners (orphans included) for the other `service`/`schedule` actions; every pair (plus unit-only IDs for `log`) elsewhere; nothing for `add`. `unmount` does not check the mount state | Confirmed |
| D96 | Only long options are offered (plus `--help`); short forms work but are not listed. Given options are not offered again, except `edit --set`/`--unset`. Unit-only and hidden words (`ready`, `notify`, `__complete`) are never offered | Confirmed |
| D97 | Values are completed for enum options (`--sync-mode`, `--cache-mode`, `--schedule`, `edit --set` enum keys, `log -n all`, `log --since`), paths for `--local`/`--cache-dir`/`--filter-from`, and remotes for `--remote`. No path completion after `--set KEY=`, no remote paths after `name:`, no `RCLONE_ARG` | Confirmed |
| D98 | After `--`, `sync`, `mount`, and `log` complete file names; rclone's and journalctl's own options are not completed | Confirmed |
| D99 | The bash shim uses bash-completion's `_get_comp_words_by_ref -n =:` and `_filedir` when loaded, with a `COMP_WORDS`/`compgen` fallback; the zsh shim uses `compadd` and `_files`. No descriptions | Confirmed |
| D100 | No `rclonex completion` print command and no `eval`. `install.sh` links the bash shim into the bash-completion user directory (`--force` to replace another file; failures only warn) and prints the zsh `fpath` line without editing rc files; `--uninstall` removes the link only when it points into an rclonex clone | Confirmed |
| D101 | Tests drive `__complete` directly; the bash shim is tested by setting `COMP_WORDS`/`COMP_CWORD`; zsh tests run only when `zsh` is installed, and CI installs it. A test checks that each command's long options in its help match what `__complete` offers | Confirmed |

## Tests (D101)

`tests/test_complete.sh`, with fixture pairs (two sync pairs, two mount
pairs, one invalid file), unit files (a mount unit, a schedule timer, an
orphan timer), and the `rclone` mock replying to `listremotes`:

- **Commands.** `__complete ''` lists every command and `help`, not
  `__complete`; `__complete sy` includes `sync`; `help ''` lists commands.
- **Pairs by context.** `sync ''` → sync pairs only; `sync docs ''` →
  the other sync pair; `mount ''`, `unmount ''`, `service enable ''` →
  mount pairs; `service disable ''` → the mount unit's pair;
  `schedule restart ''` → the timer pairs, orphan included; `log ''` →
  every pair plus the orphan; `add ''` → nothing; `edit docs ''` → nothing.
- **Invalid file.** It is left out of the sync and mount lists but offered
  by `edit`, `remove`, `check`, and `log`; stdout has no warning and stderr
  is empty.
- **Options.** `sync --` lists `--dry-run --resync --yes --help`;
  `sync -y --` drops `--yes`; `edit docs --set A=1 --` still offers
  `--set`; `list --` → `--porcelain --help`.
- **Actions.** `service ''` and `schedule ''` → the four actions, no
  `ready`/`notify`; `service status --` → `--porcelain --help`.
- **Values.** `add x --sync-mode ''` → the modes and `none`;
  `add x -l ''` → `@dirs`; `add x --filter-from ''` → `@files`;
  `add x --remote ''` → the mock's remotes and one `rclone listremotes`
  call; `add x --schedule ''` → the shorthands; `--vol-name ''` → nothing.
- **edit keys.** `edit docs --set ''` → `PAIR_KEYS` with `=`, no
  `RCLONE_ARG=`; `edit --global --set ''` → `PAIR_GLOBAL_KEYS`;
  `edit docs --set SYNC_MODE=` → `SYNC_MODE=push` ...;
  `edit docs --unset ''` → only the keys in the file.
- **After `--`.** `sync docs -- ''` → `@files`; `remove docs -- ''` →
  nothing.
- **No side effects.** The mock call log has no `systemctl`,
  `mountpoint`, or `systemd-analyze` calls for any of the above.
- **Drift guard.** For each command and action, the long options in its
  `-h` Options section equal what `__complete <cmd> --` offers.
- **Bash shim.** Source `completion/rclonex.bash` with `rclonex` on `PATH`,
  set `COMP_WORDS`/`COMP_CWORD`, call `_rclonex`, assert `COMPREPLY`:
  without bash-completion (fallback), and with
  `/usr/share/bash-completion/bash_completion` sourced when present
  (`--set SYNC_MODE=bi` → `bisync`; skipped otherwise).
- **Zsh shim.** Skipped when `zsh` is missing: load `_rclonex` in
  `zsh -f` with a `compadd` stub and assert the candidates for
  `rclonex sync <TAB>`.

`tests/test_install.sh`:

- Install creates the completion link in a sandboxed
  `XDG_DATA_HOME`; `BASH_COMPLETION_USER_DIR` wins over it.
- Re-running keeps it; another file there → WARN without `--force`, replaced
  with `--force`; the install still succeeds either way.
- The zsh INFO line is printed.
- `--uninstall` removes a link into the clone and keeps a foreign one.
