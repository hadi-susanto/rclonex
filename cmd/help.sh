#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=lib/log.sh
source "$RCLONEX_LIB/log.sh"

# Stores the requested help topic in options[TOPIC]: empty for the overview,
# otherwise a command name. -h/--help select the help command's own section.
# shellcheck disable=SC2034,SC2178 # namerefs write to the caller's arrays
__parse_args() {
    local options_name="$1"
    local args_name="$2"
    shift 2

    local -n options_ref="$options_name"
    local -n args_ref="$args_name"

    options_ref=(
        [TOPIC]=""
    )
    args_ref=()

    while (( $# > 0 )); do
        case "$1" in
            -h | --help)
                args_ref+=("help")
                shift
                ;;

            -*)
                log_error "Unknown option: $1"

                return 2
                ;;

            *)
                args_ref+=("$1")
                shift
                ;;
        esac
    done

    if (( ${#args_ref[@]} > 0 )); then
        options_ref[TOPIC]="${args_ref[0]}"
    fi
}

# shellcheck disable=SC2034,SC2178 # namerefs write to the caller's arrays
__validate_options() {
    local args_name="$2"
    local -n args_ref="$args_name"

    if (( ${#args_ref[@]} > 1 )); then
        log_error "Too many arguments: help takes at most one command"

        return 2
    fi
}

__help_overview() {
    cat <<'EOF'
Usage: rclonex <command> [options] [arguments]

Manage rclone pairs (a remote path plus a local directory) for syncing,
mounting, and permanent mounts as systemd user services.

Commands:
  list                List pairs
  add <pair>          Create a pair
  remove <pair>       Delete a pair file
  edit <pair>         Change a pair (or --global defaults) interactively
  sync <pair>...      Sync pairs (push, pull, bisync, copy, or move)
  mount <pair>        Mount a mount pair (in the background by default)
  unmount <pair>      Unmount a pair
  service <action>    Run a mount pair as a systemd user service
  schedule <action>   Run a sync pair on a timer (systemd user timer)
  check [<pair>]      Check rclone, remotes, and pair files (read-only)
  log <pair>          Show what the pair's service or schedule logged
  help [<command>]    Show this overview or the help of one command

Run 'rclonex help <command>', 'rclonex <command> help', or
'rclonex <command> --help' for details on a command.

Notes:
  Configuration lives in ~/.config/rclonex, or $XDG_CONFIG_HOME/rclonex
  when XDG_CONFIG_HOME is set (override with RCLONEX_CONFIG_DIR).
  -y/--yes skips confirmations; without a terminal a needed confirmation
  fails unless -y is given.
  Set NO_COLOR to disable colors, FORCE_COLOR to force them.

Exit codes:
  0  success
  1  failure, or a declined confirmation
  2  usage error, unknown pair, or a confirmation needed without a terminal
  130, 143  sync was interrupted (Ctrl+C, kill)
EOF
}

__help_help() {
    cat <<'EOF'
Usage: rclonex help [<command>]
       rclonex <command> help
       rclonex <command> -h|--help

Without a command, shows the overview of all commands. With a command,
shows that command's usage, options, and examples.

Examples:
  rclonex help
  rclonex help help
EOF
}

__help_list() {
    cat <<'EOF'
Usage: rclonex list [--porcelain]

Lists the configured pairs: ID, remote, local directory, sync mode, whether
LOCAL is mounted, the state of the pair's service, and how many extra rclone
flags (RCLONE_ARG lines) the pair has.
Pairs whose file is invalid are skipped with a warning.

Options:
  --porcelain   Tab-separated rows without a header or colors, for scripts.
                Columns: pair, remote, local, sync mode (empty when unset),
                mounted (yes, no, or stale), service enabled and active ("-" without
                a service, "?" when systemd cannot be reached), and the
                number of RCLONE_ARG lines (0 when none).
                New columns are only ever appended.

Examples:
  rclonex list
  rclonex list --porcelain | cut -f1
EOF
}

__help_add() {
    cat <<'EOF'
Usage: rclonex add <pair> [-r R] [-l L] [-s M] [-f F] [mount options]
                         [schedule options]

Creates pairs.d/<pair>.conf. Missing values are asked for on a terminal;
without one, --remote and --local are required. An existing pair is never
overwritten. For a mount pair (sync mode none) on a terminal, it offers to
set the mount options too; an empty answer keeps the default. For a sync
pair it offers to set a schedule; add never enables it (run 'rclonex
schedule enable <pair>').

Extra rclone flags are not set by add: write them by hand in the pair file
as RCLONE_ARG lines (see docs/advanced-features.md).

Arguments:
  <pair>                 Letters, digits, _ and -, starting with a letter or digit

Options:
  -r, --remote R         rclone remote and path, such as onedrive:Documents
  -l, --local L          Absolute local directory (~/ allowed); not / or ~ itself
  -s, --sync-mode M      push, pull, bisync, copy-push, copy-pull, move-push,
                         move-pull, or none (needed by sync; asked for on a
                         terminal when not given)
  -f, --filter-from F    Absolute path (~/ allowed) of an rclone filter file

Mount options (mount pairs only: no -s, or -s none):
  --vol-name N           Volume and device name (MOUNT_VOL_NAME)
  --cache-mode M         off, minimal, writes, or full (MOUNT_CACHE_MODE)
  --cache-dir D          Absolute cache directory (MOUNT_CACHE_DIR)
  --cache-max-size S     Cache size limit, such as 10G (MOUNT_CACHE_MAX_SIZE)
  --cache-max-age A      Cache age limit, such as 720h (MOUNT_CACHE_MAX_AGE)

Schedule options (sync pairs only; see 'rclonex help schedule'):
  --schedule SPEC        15m, 1h, 1d, or a calendar expression (SCHEDULE)
  --on-ac-power          Skip scheduled runs on battery (SCHEDULE_AC_POWER)
  --random-delay D       Random delay before each run, such as 5m
                         (SCHEDULE_RANDOM_DELAY)

Examples:
  rclonex add documents
  rclonex add documents -r onedrive:Documents -l ~/Documents -s bisync
  rclonex add backup -r onedrive:Backup -l ~/Backup -s copy-push --schedule 1d
  rclonex add onedrive -r onedrive: -l /media/OneDrive --vol-name OneDrive --cache-mode full
EOF
}

__help_sync() {
    cat <<'EOF'
Usage: rclonex sync <pair>... [--dry-run] [--resync] [-y] [-- <rclone args>...]

Syncs each sync pair in its SYNC_MODE:
  push       rclone sync LOCAL REMOTE     (deletes extra files on REMOTE)
  pull       rclone sync REMOTE LOCAL     (deletes extra files on LOCAL)
  bisync     rclone bisync LOCAL REMOTE
  copy-push  rclone copy LOCAL REMOTE
  copy-pull  rclone copy REMOTE LOCAL
  move-push  rclone move LOCAL REMOTE     (deletes moved files from LOCAL)
  move-pull  rclone move REMOTE LOCAL     (deletes moved files from REMOTE)

copy and move never delete extra files on the destination, but like sync
they overwrite destination files that differ. move keeps the source's
directories, now empty.

Each remote is checked first (configured and reachable), and a LOCAL that
is a mount point is refused. A failing pair
does not stop the others; the exit status is 1 when any pair failed.
Ctrl+C or kill (SIGTERM) stops rclone and every remaining pair; the exit
status is then 130 or 143.
push, pull, move-push, and move-pull show the plan and ask for confirmation
unless -y or --dry-run is given.

A pair never syncs twice at once: each run locks the pair (flock), and a
pair that another sync holds fails at once with that sync's PID and the
lock file; kill stops that sync, rclone included. The lock ends with the
process, so the file never needs to be deleted. A failed bisync can also be rclone's own lock, held by another
bisync of the same paths or left by an interrupted run (see rclone's
--max-lock).

Each pair's RCLONE_ARG lines go to rclone after rclonex's own arguments.
Arguments after -- come last, for every listed pair, so they win for this
run. They do not skip the confirmation; use rclonex's --dry-run and
--resync rather than rclone's. Each pair's full rclone command is logged
before it runs. See docs/advanced-features.md.

Options:
  --dry-run     Pass --dry-run to rclone; nothing changes, no confirmation
  --resync      Pass --resync to bisync (needed on its first run); only
                allowed when every pair is bisync. Never added automatically.
  -y, --yes     Skip the confirmation

Examples:
  rclonex sync documents --dry-run
  rclonex sync documents photos -y
  rclonex sync notes --resync
  rclonex sync documents -- -v
  rclonex sync notes -- --force
EOF
}

__help_mount() {
    cat <<'EOF'
Usage: rclonex mount <pair> [--foreground] [-- <rclone args>...]

Mounts the pair's REMOTE at LOCAL with rclone mount, using the pair's
MOUNT_* settings (defaults from rclonex.conf). Only mount pairs, which have
no SYNC_MODE, can be mounted; sync pairs and mount pairs never share LOCAL.

LOCAL is created when missing and must be empty. A LOCAL that is already a
mount point is refused. A stale mount left at LOCAL (its rclone is gone, so
access fails with "Transport endpoint is not connected") is cleared first.

With --foreground, Ctrl+C while something still uses LOCAL (a shell cd'd
into it, an open file) makes rclone's unmount fail and leaves such a stale
mount; the next 'rclonex mount' or 'rclonex unmount' clears it.

The pair's RCLONE_ARG lines go to rclone after rclonex's own arguments,
also for its service. Arguments after -- come last, so they override the
MOUNT_* settings and RCLONE_ARG for this mount. --daemon is refused after
--: rclonex uses it unless --foreground is given. The full rclone command
is logged. See docs/advanced-features.md.

Options:
  --foreground  Stay in the foreground (rclone replaces this process);
                stop with Ctrl+C. Used by systemd services.

Examples:
  rclonex mount photos
  rclonex mount photos --foreground
  rclonex mount photos -- --vfs-cache-mode=full
EOF
}

__help_unmount() {
    cat <<'EOF'
Usage: rclonex unmount <pair>

Unmounts the pair's LOCAL with fusermount3 -u (or fusermount -u). Does
nothing when it is not mounted. Fails while files are still open in LOCAL;
a live mount is never unmounted lazily. A stale mount (rclone is gone) is
cleared with -u, then -uz when it is still busy.

Examples:
  rclonex unmount photos
EOF
}

__help_remove() {
    cat <<'EOF'
Usage: rclonex remove <pair> [-y]

Deletes the pair file. Files in LOCAL and on the remote are not touched.
Refused while the pair has a service unit (run 'rclonex service disable'
first) or LOCAL is mounted (run 'rclonex unmount' first).

Options:
  -y, --yes     Skip the confirmation (required without a terminal)

Examples:
  rclonex remove photos
  rclonex remove photos -y
EOF
}

__help_service() {
    cat <<'EOF'
Usage: rclonex service enable|disable|restart <pair>
       rclonex service status [<pair>] [--porcelain]

Runs a mount pair permanently as the systemd user service
rclonex-<pair>.service. The unit only runs 'rclonex mount --foreground
<pair>', so the pair file stays the only source of settings.

Actions:
  enable     Write the unit, then enable and start it. LOCAL is created when
             missing and must be empty. Re-running it after a change
             rewrites the unit; run 'restart' to apply it.
  disable    Stop and disable the service, then delete the unit. The unit is
             kept when stopping fails (for example files open in LOCAL).
  restart    Restart the service, for example after 'rclonex edit'.
  status     Table of rclonex services: pair, enabled, active, pair file
             (ok, orphan, invalid), managed by rclonex.

Options:
  --porcelain   With status: tab-separated rows, no header or colors

Without linger, user services start only when you log in. To start them at
boot, run: loginctl enable-linger "$USER" (rclonex never runs it).

Examples:
  rclonex service enable photos
  rclonex service status
  rclonex service restart photos
EOF
}

__help_schedule() {
    cat <<'EOF'
Usage: rclonex schedule enable <pair> [--schedule SPEC] [--on-ac-power]
                               [--random-delay D] [-y]
       rclonex schedule disable|restart <pair>
       rclonex schedule status [<pair>] [--porcelain]

Runs a sync pair on a timer: the systemd user units rclonex-<pair>.timer and
rclonex-<pair>.service run 'rclonex sync <pair> -y'. The pair file is the
only source of settings (SCHEDULE, SCHEDULE_AC_POWER, SCHEDULE_RANDOM_DELAY).

Actions:
  enable     Write the given options to the pair file, show the plan and ask
             (unless -y), then write the units and start the timer. Asks for
             SCHEDULE on a terminal when it is not set. Every scheduled run
             syncs without asking, so push, pull, and move delete files.
  disable    Stop the timer and delete the units. A running sync finishes.
             The SCHEDULE keys stay in the pair file.
  restart    Rebuild the units from the pair file and restart the timer, for
             example after 'rclonex edit'. A running sync is not stopped.
  status     Table of schedules: pair, enabled, next run, last run, result,
             schedule, pair file (ok, orphan, invalid), managed by rclonex.

SCHEDULE:
  15m, 1h, 1d   Every 15 minutes, hour, or day. Minutes must divide 60
                (1 2 3 4 5 6 10 12 15 20 30), hours 24 (1 2 3 4 6 8 12).
  02:30         A systemd calendar expression, here every day at 02:30.
                Others: 'Mon..Fri 09:00', '*-*-01 03:00', '08,12,18:00'.
                Preview one with: systemd-analyze calendar --iterations=5 '...'

Options:
  --schedule SPEC     With enable: set SCHEDULE first
  --on-ac-power       With enable: SCHEDULE_AC_POWER=true (skip runs on battery)
  --random-delay D    With enable: SCHEDULE_RANDOM_DELAY (30s, 5m, 1h, 0 = none)
  -y, --yes           With enable: skip the confirmation
  --porcelain         With status: tab-separated rows, no header or colors

SCHEDULE_AC_POWER and SCHEDULE_RANDOM_DELAY may also be defaults in
rclonex.conf (rclonex edit --global); a pair's own value wins.

A run is skipped, without a failure notice, while the remote is unreachable
or another sync of the pair is running. A failed run shows a desktop
notification (notify-send); 'rclonex log <pair> --last' shows what the
run logged. A missed run happens once at the next login. The first run
of a bisync pair needs 'rclonex sync <pair> --resync'. See docs/schedule.md.

Used by the units:
  ready <pair>    Exit 1 to skip this run (remote unreachable, pair locked)
  notify <unit>   Show the failure notice of a schedule unit

Examples:
  rclonex schedule enable docs --schedule 15m
  rclonex schedule enable notes --schedule "Mon..Fri 09:00" --on-ac-power -y
  rclonex schedule status
  rclonex schedule restart docs
  rclonex schedule disable docs
EOF
}

__help_check() {
    cat <<'EOF'
Usage: rclonex check [<pair>] [--offline]

Read-only health check. Prints one line per check (OK, WARN, FAIL, SKIP,
INFO) and a summary on stderr: rclone and its version, fusermount3 and
mountpoint, rclonex.conf, ignored files in pairs.d, and for each pair its
file, remote (configured and reachable), LOCAL directory, FILTER_FROM
file, whether a sync pair still has a service, and its SCHEDULE (valid,
enabled, units up to date). Then services and schedules: the systemd user
manager, each rclonex unit (its command exists, orphan units), linger, the
manager's PATH and RCLONE_CONFIG, and for schedules systemd 243 or newer,
systemd-analyze, and notify-send.

Arguments:
  <pair>        Check only this pair and its unit (plus rclone, fuse, and
                rclonex.conf)

Options:
  --offline     Skip the reachability checks (no network)

Exits 1 when any check fails.

Examples:
  rclonex check
  rclonex check documents --offline
EOF
}

__help_log() {
    cat <<'EOF'
Usage: rclonex log <pair> [options] [-- <journalctl args>...]

Show what the pair's systemd units logged: its mount service, or its
scheduled syncs and timer. Runs journalctl --user. Manual runs in a
terminal are not in the journal. Works after the pair or its units are
removed, as long as the journal still has the lines.

Options:
  -n, --lines N    Show the last N lines (default 100, or all)
  -f, --follow     Keep printing new lines
      --since T    Start at T (journalctl time: today, -1h, '2026-12-16 08:00')
      --last       Only the latest run of the service, a skipped one
                   included (with -f, a new run is not followed)
  -h, --help       Show this help

Arguments after -- go to journalctl unchanged.
Tip: RCLONE_ARG="--verbose" in the pair file makes rclone log what it does.

Exit codes: journalctl's status; 1 when journalctl is missing or --last
cannot read the journal; 2 on a usage error.

Examples:
  rclonex log docs
  rclonex log docs --last
  rclonex log photos -f
  rclonex log docs --since today
  rclonex log docs -- -o cat --no-pager
EOF
}

__help_edit() {
    cat <<'EOF'
Usage: rclonex edit <pair> [--set KEY=VALUE]... [--unset KEY]...
       rclonex edit -g|--global [--set KEY=VALUE]... [--unset KEY]...

Without options, asks for every key with its current value filled in: Enter
keeps it, editing changes it, and clearing the line unsets it (it then falls
back to rclonex.conf or the built-in default). Mount settings are asked only
for mount pairs; choosing a sync mode removes them. Schedule settings are
asked only for sync pairs; choosing no sync mode removes them. It shows the
changes and asks before saving. Comments in the file are kept.

The file is replaced only when the result is valid. After saving, a running
service keeps the old settings until 'rclonex service restart <pair>', and
a changed schedule needs 'rclonex schedule restart <pair>'. While a pair has
a schedule, SYNC_MODE and SCHEDULE cannot be removed.

To edit by hand, open ~/.config/rclonex/pairs.d/<pair>.conf (or
rclonex.conf) in any editor, then run 'rclonex check <pair>'.

RCLONE_ARG lines (extra rclone flags, one per line) are only edited by hand:
edit lists them and keeps them, --set/--unset RCLONE_ARG is refused, and
adding or removing SYNC_MODE warns that they must fit the new command. See
docs/advanced-features.md.

Options:
  --set KEY=VALUE        Set a key without prompting (no terminal needed);
                         an empty VALUE unsets it. Repeatable.
  --unset KEY            Remove a key so it falls back to its default.
                         Repeatable.
  -g, --global           Edit rclonex.conf, the defaults for every pair
                         (FILTER_FROM and the MOUNT_CACHE_* keys)

Examples:
  rclonex edit documents
  rclonex edit photos --set MOUNT_VOL_NAME=Photos --unset MOUNT_CACHE_MODE
  rclonex edit --global --set MOUNT_CACHE_MAX_SIZE=5G
EOF
}

# shellcheck disable=SC2034 # args is filled and read through namerefs
main() {
    local -A options=()
    local -a args=()

    __parse_args options args "$@" || return $?
    __validate_options options args || return $?

    case "${options[TOPIC]}" in
        "")
            __help_overview
            ;;

        help)
            __help_help
            ;;

        list)
            __help_list
            ;;

        add)
            __help_add
            ;;

        edit)
            __help_edit
            ;;

        sync)
            __help_sync
            ;;

        check)
            __help_check
            ;;

        mount)
            __help_mount
            ;;

        remove)
            __help_remove
            ;;

        service)
            __help_service
            ;;

        schedule)
            __help_schedule
            ;;

        unmount)
            __help_unmount
            ;;

        log)
            __help_log
            ;;

        *)
            log_error "Unknown command: ${options[TOPIC]} (see 'rclonex help')"

            return 2
            ;;
    esac
}

main "$@"
