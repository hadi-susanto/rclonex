#!/usr/bin/env bash

if [[ -n "${__RCLONEX_COLOR_LOADED:-}" ]]; then
    return 0
fi

readonly __RCLONEX_COLOR_LOADED=1

declare -grA __RCLONEX_COLOR_CODES=(
    [red]=$'\e[31m'
    [green]=$'\e[32m'
    [yellow]=$'\e[33m'
    [blue]=$'\e[34m'
    [bold]=$'\e[1m'
    [dim]=$'\e[2m'
    [reset]=$'\e[0m'
)

##
# color_enabled <fd>
#
# Decides whether output written to a file descriptor should be colored.
# A non-empty NO_COLOR disables colors. Otherwise a FORCE_COLOR that is set,
# non-empty and not 0 enables them. Otherwise the fd's TTY state decides.
#
# Parameters:
#   fd    File descriptor number, such as 1 or 2.
#
# Returns:
#   1 when output on the fd should not be colored.
#
color_enabled() {
    local fd="$1"

    if [[ -n "${NO_COLOR:-}" ]]; then
        return 1
    fi

    if [[ -n "${FORCE_COLOR:-}" && "${FORCE_COLOR}" != "0" ]]; then
        return 0
    fi

    [[ -t "$fd" ]]
}

##
# color_code <fd> <name>
#
# Prints the ANSI escape sequence for a color or style, or nothing when
# output on the fd should not be colored.
#
# Parameters:
#   fd      File descriptor the colored text is written to.
#   name    One of red, green, yellow, blue, bold, dim, reset.
#
# Output:
#   Prints the escape sequence without a trailing newline.
#
# Returns:
#   1 when the name is unknown.
#
color_code() {
    local fd="$1"
    local name="$2"

    if [[ -z "${__RCLONEX_COLOR_CODES[$name]+set}" ]]; then
        return 1
    fi

    if color_enabled "$fd"; then
        printf '%s' "${__RCLONEX_COLOR_CODES[$name]}"
    fi

    return 0
}
