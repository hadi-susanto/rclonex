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
  edit <pair>         Edit a pair file in your editor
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

Lists the configured pairs: ID, remote, local directory, and sync mode.
Pairs whose file is invalid are skipped with a warning.

Options:
  --porcelain   Tab-separated rows without a header or colors, for scripts.
                Columns: pair, remote, local, sync mode (empty when unset).
                New columns are only ever appended.

Examples:
  rclonex list
  rclonex list --porcelain | cut -f1
EOF
}

__help_add() {
    cat <<'EOF'
Usage: rclonex add <pair> [-r R] [-l L] [-s M] [-f F]

Creates pairs.d/<pair>.conf. Missing values are asked for on a terminal;
without one, --remote and --local are required. An existing pair is never
overwritten. Mount settings (MOUNT_*) are changed with 'rclonex edit'.

Arguments:
  <pair>                 Letters, digits, _ and -, starting with a letter or digit

Options:
  -r, --remote R         rclone remote and path, such as onedrive:Documents
  -l, --local L          Absolute local directory (~/ allowed); not / or ~ itself
  -s, --sync-mode M      push, pull, bisync, or none (needed by sync; asked
                         for on a terminal when not given)
  -f, --filter-from F    Absolute path (~/ allowed) of an rclone filter file

Examples:
  rclonex add documents
  rclonex add documents -r onedrive:Documents -l ~/Documents -s none
  rclonex add documents --remote onedrive:Documents --local ~/Documents --sync-mode bisync
EOF
}

__help_edit() {
    cat <<'EOF'
Usage: rclonex edit <pair>

Opens a copy of the pair file in $VISUAL, $EDITOR, nano, or vi. The pair
file is replaced only when the edited copy is valid; otherwise you can edit
again or discard the change. Needs a terminal.

Examples:
  rclonex edit documents
  EDITOR="code --wait" rclonex edit documents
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

        *)
            log_error "Unknown command: ${options[TOPIC]} (see 'rclonex help')"

            return 2
            ;;
    esac
}

main "$@"
