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

        *)
            log_error "Unknown command: ${options[TOPIC]} (see 'rclonex help')"

            return 2
            ;;
    esac
}

main "$@"
