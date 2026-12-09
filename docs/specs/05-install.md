# 05 — `feature/install`

Adds the standalone installer and the user documentation.

## Files

| File | Change |
|---|---|
| `install.sh` | new, executable |
| `README.md` | new |
| `CLAUDE.md` | any details this step pins down |

## `install.sh`

`./install.sh [--bin-dir DIR] [--force] [--uninstall] [-h|--help]`

It is standalone: it sources nothing from `lib/` and carries its own small
`__log_info`/`__log_warn`/`__log_error`/`__log_success`. Those helpers follow
the same prefix format, use stderr, and respect `NO_COLOR`/`FORCE_COLOR`.
Strict mode and `main()` are required as usual.

Top-level guard before `main` (the one place `exit` is allowed): refuse when
`EUID` is 0 (`rclonex is user-only; run without sudo`), exit 1.

Resolution:
- `repo` = `dirname "$(readlink -f "${BASH_SOURCE[0]}")"`
- `bin_dir` = `--bin-dir`, else `$RCLONEX_BIN_DIR`, else `$HOME/.local/bin`
- `link` = `$bin_dir/rclonex`, `target` = `$repo/rclonex`
- `config_dir` = `$RCLONEX_CONFIG_DIR`, else
  `${XDG_CONFIG_HOME:-$HOME/.config}/rclonex`

Install:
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
   the line to add to the shell rc), `rclone` is missing (link to
   rclone.org/install), `fusermount3`/`fusermount` is missing (suggest the
   distro `fuse3` package). Never install anything.
6. `log_success`, followed by quick-start hints (`rclonex add`,
   `rclonex check`).

Uninstall (`--uninstall`; `--force` is ignored here and triggers a warning):
- `link` is a symlink resolving to `target` → remove it.
- `link` is missing → info, exit 0.
- Anything else → error, exit 1. It never removes a link that points
  elsewhere.
- Print how to clean up the rest without doing it:
  `rclonex service disable <pair>` for each pair (list the managed units it
  finds), then `rm -r <config_dir>`.

## `README.md`

Sections:
1. What it is (one paragraph) and its requirements (Linux, Bash 4.3+,
   rclone, FUSE 3, systemd user session for services).
2. Install: `git clone`, `./install.sh`, the PATH note, uninstall.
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

Bash 4.3+ is required for namerefs (`local -n`). The entrypoint does not
check the version. If it should, add the check here and record it.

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
- `EUID` 0 is refused. Test this by running the guard function with a
  faked value, not with sudo.
- With `PATH` lacking `bin_dir`, rclone and fusermount: three warnings and
  exit 0.
- Through the installed link, `rclonex help` works from another directory.
- Every example in the README runs as written against the mocks.
