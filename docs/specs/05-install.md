# 05 — `feature/install`

Adds the standalone installer and the user documentation.

## Files

| File | Change |
|---|---|
| `install.sh` | new, executable |
| `rclonex` | Bash 4.4 guard (D19, D24) |
| `README.md` | new |
| `CLAUDE.md` | any details this step pins down |
| `.github/workflows/ci.yml` | ShellCheck also covers `install.sh` |
| `tests/test_install.sh`, `tests/test_readme.sh` | new |

## `install.sh`

A bootstrap installer (D26), run without a clone:

```bash
curl -fsSL https://raw.githubusercontent.com/hadi-susanto/rclonex/main/install.sh | bash
curl -fsSL https://raw.githubusercontent.com/hadi-susanto/rclonex/main/install.sh | bash -s -- --force
```

or from an existing clone as `./install.sh`. Usage:

`install.sh [--dir DIR] [--branch B] [--bin-dir DIR] [--force] [--uninstall] [-h|--help]`

It is standalone: it sources nothing from `lib/` and carries its own small
`__log_info`/`__log_warn`/`__log_error`/`__log_success`. Those helpers follow
the same prefix format, use stderr, and respect `NO_COLOR`/`FORCE_COLOR`.
Strict mode and `main()` are required as usual. It never uses `sudo` and never
installs packages (D29).

The guards and `main` run when the script is executed or piped into `bash`,
but not when it is sourced, so tests can source it and call the guard
functions with fake values (D20). Piped, `BASH_SOURCE[0]` is empty. `EUID` and
`BASH_VERSINFO` are read-only, so the functions take the values as arguments:

```bash
if [[ -z "${BASH_SOURCE[0]:-}" || "${BASH_SOURCE[0]}" == "$0" ]]; then
    __require_bash "${BASH_VERSINFO[0]}" "${BASH_VERSINFO[1]}" || exit 1
    __refuse_root "$EUID" || exit 1
    main "$@"
fi
```

- `__require_bash <major> <minor>` returns 1 below Bash 4.4 (D19).
- `__refuse_root <euid>` returns 1 for 0 (`rclonex is user-only; run without
  sudo`).

This is the one place in `install.sh` where `exit` is allowed.

### Options (D27)

Flags work the same through the pipe (`bash -s -- <flags>`). Value options
fall back to environment variables; on/off switches are flags only.

| Flag | Environment | Default |
|---|---|---|
| `--dir DIR` | `RCLONEX_DIR` | `$PWD/rclonex` (D26) |
| `--branch B` | `RCLONEX_BRANCH` | the remote's default branch |
| `--bin-dir DIR` | `RCLONEX_BIN_DIR` | `$HOME/.local/bin` |
| `--force` | — | off |
| `--uninstall` | — | off |

`--dir` and `--bin-dir` are made absolute with `readlink -m` right after they
are chosen; only the resolved paths are used and printed (D25).

### Where the clone comes from (D31)

- **Local mode:** the script is a file and an `rclonex` entrypoint sits next
  to it. `repo` is that directory; nothing is cloned or pulled. `--dir` and
  `--branch` are ignored with a warning.
- **Bootstrap mode:** otherwise (piped, or a copy of the script). `repo` is
  `--dir`.
  1. `git` must be on `PATH`, else error with a hint (`sudo apt install git`),
     printed and never run (D29).
  2. `repo` is an rclonex clone (it has `.git`, both are owned by the
     current user, and its `remote.origin.url` ends with
     `hadi-susanto/rclonex[.git]`): `git pull --ff-only`.
     `--branch` is ignored with a warning (D30).
  3. `repo` exists but is not an rclonex clone: error, touch nothing (D30).
  4. `repo` does not exist: choose the URL (D28) and
     `git clone [--branch B] -- <url> <repo>`.

The URL (D28): when `ssh` exists and
`ssh -T -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=yes git@github.com`
prints `successfully authenticated`, use `git@github.com:hadi-susanto/rclonex.git`,
otherwise `https://github.com/hadi-susanto/rclonex.git`. Unlike the other
bootstraps it never uses `accept-new`: a github.com host key that is not
already in `known_hosts` means HTTPS, so a first-contact MITM cannot serve the
clone.

### Install

`bin_dir` as above, `link` = `$bin_dir/rclonex`, `target` = `$repo/rclonex`,
`config_dir` = `$RCLONEX_CONFIG_DIR`, else `${XDG_CONFIG_HOME:-$HOME/.config}/rclonex`.

1. Make sure `$repo/rclonex` exists and is executable. If it is not
   executable, `chmod +x` it, since that file belongs to the repo.
2. `mkdir -p "$bin_dir"`.
3. Handle what is already at `link`:

   | Present | Action |
   |---|---|
   | nothing | create the link |
   | a symlink resolving to `target` | `log_info "already installed"` and continue |
   | another link or a file, with `--force` | replace it (`ln -sfn`) and warn about what was replaced |
   | another link or a file, without `--force` | error, return 1 |
   | a directory | always an error |

4. `mkdir -p "$config_dir/pairs.d"`. Never touch existing files.
5. Warnings that never fail the install: `bin_dir` is not on `PATH` (print
   `export PATH="<bin_dir>:$PATH"` to add to `~/.bashrc` or `~/.profile`, with
   no shell detection; D23), `rclone` is missing (link to
   rclone.org/install), `fusermount3`/`fusermount` is missing (suggest the
   distro `fuse3` package).
6. `log_success` naming the clone, a reminder that services run from it (do
   not move or delete it), and quick-start hints (`rclonex add`,
   `rclonex check`).

### Uninstall (D32)

`--uninstall`; `--force`, `--branch` are ignored with a warning. Nothing is
cloned or pulled.

- `link` is missing → info, exit 0.
- `link` is a symlink resolving to `<X>/rclonex`, where `X` is the local-mode
  repo or an rclonex clone (as in bootstrap step 2) → remove it. `--dir` is
  not needed: the link names its clone.
- Anything else → error, exit 1. It never removes a link that points
  elsewhere.
- Print how to clean up the rest without doing it:
  `<X>/rclonex service disable <pair>` for each managed unit it finds, then
  `rm -r <X>` and `rm -r <config_dir>`. Units never block the uninstall (D22):
  they run `<X>/rclonex` directly, so they keep working without the link.
  When any exist, warn that deleting the clone breaks them. The unit
  directory is `$RCLONEX_UNIT_DIR`, else
  `${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user`, and a unit counts as
  managed when its first line is `# Managed by rclonex`.

## `README.md`

Sections:
1. What it is (one paragraph) and its requirements (Linux, Bash 4.4+,
   rclone, FUSE 3, systemd user session for services).
2. Install: the `curl | bash` one-liner first, stating clearly that it
   clones into `./rclonex` under the current directory (so `cd` to where the
   clone should live first), that services run from that clone (never move or
   delete it), flags through `bash -s --`, updating by running it again from
   the same directory, then `git clone && ./install.sh` as the alternative,
   the PATH note, and uninstall.
3. Quick start: `rclone config`, `rclonex add`, `rclonex check`,
   `rclonex sync --dry-run`, `rclonex mount`, `rclonex service enable`.
4. Configuration: directory layout, pair file format and rules, a key table,
   `rclonex.conf` defaults, disabling a pair by renaming it.
5. Commands: one subsection per command, consistent with `help.sh`.
6. Services: how the unit works, `service restart` after edits, linger,
   logs via `journalctl --user -u rclonex-<pair>`.
7. Safety notes: push and pull delete files on the destination, the first
   bisync run needs `--resync`, use `--dry-run` first.
8. Environment variables: `RCLONEX_CONFIG_DIR`, `RCLONEX_UNIT_DIR`,
   `RCLONEX_PROMPT`, `RCLONEX_BIN_DIR`, `NO_COLOR`, `FORCE_COLOR`, `VISUAL`,
   `EDITOR`.
9. License: MIT.

## Bash version (D19, D24)

Bash 4.4+ is required. Namerefs (`local -n`) need 4.3, but before 4.4
`"${arr[@]}"` of an empty array is an unbound variable under `set -u`, and the
code relies on that working everywhere.

The `rclonex` entrypoint checks the version inline, at top level before
`main`, using only syntax old Bash versions can parse, and prints a plain
message (`log.sh` is not loaded yet):

```bash
if (( BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 4) )); then
    printf 'rclonex: Bash 4.4 or newer is required (found %s)\n' "$BASH_VERSION" >&2
    exit 1
fi
```

It is the only logic the entrypoint has besides resolving and exporting the
paths. It is not tested, because `BASH_VERSINFO` cannot be faked; the same
comparison in `install.sh` (`__require_bash`) is.

## Tests (`tests/test_install.sh`)

Each item below is a test case run under the step 1 harness.

Run everything with a temp `HOME` and `--bin-dir` inside it.

- A fresh install creates the link and `pairs.d`. Running it again prints
  "already installed" and exits 0.
- A foreign file at the link: exit 1 without `--force`. With `--force` the
  link is replaced.
- An existing `pairs.d/x.conf` is unchanged after install and uninstall.
- `--uninstall` removes only the link that points to this repo. A foreign
  link stays and the exit is 1.
- `EUID` 0 is refused: source `install.sh` and call `__refuse_root 0`
  (never sudo). `__require_bash 4 3` and `3 2` are refused, `4 4` and `5 0`
  pass.
- A relative `--bin-dir` creates the link under the absolute path, and the
  success message shows it.
- `--uninstall` with managed units lists `rclonex service disable <pair>` for
  each, warns about deleting the clone, and still exits 0.
- With `PATH` lacking `bin_dir`, rclone and fusermount: three warnings and
  exit 0.
- Through the installed link, `rclonex help` works from another directory.
- Bootstrap mode runs a copy of `install.sh` with no `rclonex` next to it,
  with stub `git` and `ssh` in the sandbox `bin/` (never the network): a
  fresh clone uses HTTPS without SSH access and SSH with it, passes
  `--branch`, and defaults to `./rclonex`; an existing rclonex clone is
  pulled (`--branch` warned about); a foreign directory is refused; a
  missing `git` fails with the hint. Piping the script into `bash -s --`
  runs `main`.
- Uninstall from bootstrap mode finds the clone through the link, without
  `--dir`.
- `tests/test_readme.sh` (D21): every line starting with `rclonex ` in the
  README's ```` ```bash ```` blocks runs against the mocks, with pairs named
  as in the examples set up in the sandbox, and never exits 2. Lines that
  need a confirmation use `-y` in the README or run through `run_tty`. Other
  commands in the README (`curl`, `git`, `rclone config`, `./install.sh`)
  are not run.
