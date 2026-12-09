#!/usr/bin/env bash

if [[ -n "${__RCLONEX_LOG_LOADED:-}" ]]; then
    return 0
fi

readonly __RCLONEX_LOG_LOADED=1

# shellcheck source=lib/color.sh
source "$RCLONEX_LIB/color.sh"

##
# log_info <message>...
#
# Writes an informational message to stderr with the [INFO] prefix.
#
# Parameters:
#   message    Words joined with spaces.
#
log_info() {
    __log_write blue "[INFO]" "$@"
}

##
# log_warn <message>...
#
# Writes a warning to stderr with the [WARN] prefix.
#
# Parameters:
#   message    Words joined with spaces.
#
log_warn() {
    __log_write yellow "[WARN]" "$@"
}

##
# log_error <message>...
#
# Writes an error to stderr with the [ERR ] prefix.
#
# Parameters:
#   message    Words joined with spaces.
#
log_error() {
    __log_write red "[ERR ]" "$@"
}

##
# log_success <message>...
#
# Writes a success message to stderr with the [ OK ] prefix.
#
# Parameters:
#   message    Words joined with spaces.
#
log_success() {
    __log_write green "[ OK ]" "$@"
}

# Prints "<colored prefix> <message>" to stderr. Never fails, so a log call
# cannot trip `set -e` in the caller.
__log_write() {
    local log_color="$1"
    local log_prefix="$2"
    shift 2

    local log_start=""
    local log_reset=""

    log_start="$(color_code 2 "$log_color")" || log_start=""
    log_reset="$(color_code 2 reset)" || log_reset=""

    printf '%s%s%s %s\n' "$log_start" "$log_prefix" "$log_reset" "$*" >&2 || true

    return 0
}
