#!/usr/bin/env bash
#
# Prompt loader. Picks one backend when sourced and sources it; the backend
# defines ask_text, ask_confirm, and ask_choice. Sourcing never fails and
# never reads input: a missing terminal is reported when a function is
# called, so commands can source this file and still run with -y.

if [[ -n "${__RCLONEX_PROMPT_LOADED:-}" ]]; then
    return 0
fi

readonly __RCLONEX_PROMPT_LOADED=1

# shellcheck source=lib/log.sh
source "$RCLONEX_LIB/log.sh"

# Picks the backend name. Only the basic backend exists until the whiptail
# backend lands; RCLONEX_PROMPT=whiptail then falls back with a warning.
__prompt_select_backend() {
    case "${RCLONEX_PROMPT:-}" in
        "" | basic)
            ;;

        whiptail)
            log_warn "RCLONEX_PROMPT=whiptail: whiptail backend not available yet, using basic"
            ;;

        *)
            log_warn "RCLONEX_PROMPT=${RCLONEX_PROMPT}: unknown backend, using basic"
            ;;
    esac

    printf 'basic\n'
}

# Name of the active backend (basic or whiptail).
RCLONEX_PROMPT_BACKEND="$(__prompt_select_backend)"
readonly RCLONEX_PROMPT_BACKEND

case "$RCLONEX_PROMPT_BACKEND" in
    basic)
        # shellcheck source=lib/__prompt-basic.sh
        source "$RCLONEX_LIB/__prompt-basic.sh"
        ;;
esac
