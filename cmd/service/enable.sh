#!/usr/bin/env bash
set -euo pipefail

# rclonex service enable <pair>: writes the pair's unit, then enables and
# starts it. Started by cmd/service.sh.

# shellcheck source=lib/log.sh
source "$RCLONEX_LIB/log.sh"
# shellcheck source=lib/pairs.sh
source "$RCLONEX_LIB/pairs.sh"
# shellcheck source=lib/rclone.sh
source "$RCLONEX_LIB/rclone.sh"
# shellcheck source=lib/fuse.sh
source "$RCLONEX_LIB/fuse.sh"
# shellcheck source=lib/systemd.sh
source "$RCLONEX_LIB/systemd.sh"

# shellcheck disable=SC2034 # namerefs write to the caller's arrays
__parse_args() {
    local options_name="$1"
    local args_name="$2"
    shift 2

    local -n options_ref="$options_name"
    local -n args_ref="$args_name"

    options_ref=(
        [HELP]=0
    )
    args_ref=()

    while (( $# > 0 )); do
        case "$1" in
            -h | --help)
                options_ref[HELP]=1
                shift
                ;;

            --)
                shift
                args_ref+=("$@")
                break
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
}

# shellcheck disable=SC2034,SC2178 # pair_require_kind fills config; args_ref is a nameref
__validate_options() {
    local args_name="$2"
    local -n args_ref="$args_name"
    local -A config=()

    if (( ${#args_ref[@]} != 1 )); then
        log_error "service enable takes one pair${args_ref[*]:+: ${args_ref[*]}}"

        return 2
    fi

    pair_require_kind "${args_ref[0]}" mount config "run as services"
}

# Warns about settings the user manager does not share with this shell
# (D12, D18).
__check_manager_env() {
    local rclone_bin
    local rclone_dir
    local manager_path=""
    local manager_config=""

    if rclone_bin="$(command -v rclone 2>/dev/null)"; then
        rclone_dir="${rclone_bin%/*}"

        if unit_manager_env PATH manager_path && [[ ":$manager_path:" != *":$rclone_dir:"* ]]; then
            log_warn "rclone is in $rclone_dir, which is not on the systemd user manager's PATH; the service will not find it"
            log_warn "Add it to PATH in ~/.config/environment.d/*.conf, or install rclone in /usr/bin"
        fi
    fi

    if [[ -n "${RCLONE_CONFIG:-}" ]] && unit_manager_env RCLONE_CONFIG manager_config \
        && [[ "$manager_config" != "$RCLONE_CONFIG" ]]; then
        log_warn "RCLONE_CONFIG is set in this shell but not for the systemd user manager; the service uses rclone's default config"
        log_warn "Set RCLONE_CONFIG=$RCLONE_CONFIG in ~/.config/environment.d/rclone.conf, then log in again"
    fi
}

# shellcheck disable=SC2034 # exec_argv is read by name in unit_write
__enable() {
    local pair="$1"
    local -A config=()
    local -a exec_argv=()
    local file
    local active=0
    local changed=0
    local status=0
    local state=""

    pair_load "$pair" config || return 1

    if ! rclone_available; then
        log_error "rclone not found on PATH (see https://rclone.org/install/)"

        return 1
    fi

    rclone_remote_exists "${config[REMOTE]}" || status=$?

    if (( status != 0 )); then
        log_error "[$pair] remote '$(rclone_remote_name "${config[REMOTE]}")' not found in rclone listremotes"

        return 1
    fi

    file="$(unit_path "$pair")"

    if [[ -e "$file" || -L "$file" ]] && { [[ -L "$file" ]] || ! unit_is_managed "$file"; }; then
        log_error "$file exists and is not managed by rclonex; not touching it"

        return 1
    fi

    if unit_is_active "$pair"; then
        active=1
    fi

    fuse_mount_state "${config[LOCAL]}" state

    if [[ "$state" == "stale" ]]; then
        fuse_clear_stale "${config[LOCAL]}" || return 1
        state="none"
    fi

    if [[ "$state" == "mounted" ]]; then
        if (( ! active )); then
            log_error "[$pair] ${config[LOCAL]} is mounted manually; run 'rclonex unmount $pair' first"

            return 1
        fi
    else
        fuse_prepare_mount_point "${config[LOCAL]}" || return 1
    fi

    exec_argv=("$RCLONEX_ROOT/rclonex" mount --foreground "$pair")
    unit_write "$pair" exec_argv changed || return 1

    if (( changed && active )); then
        log_warn "[$pair] the unit changed while running; run 'rclonex service restart $pair' to apply it"
    fi

    if ! unit_enable_now "$pair"; then
        log_error "[$pair] systemctl --user enable --now $(unit_name "$pair") failed"
        unit_journal_hint "$pair"

        return 1
    fi

    log_success "[$pair] service enabled: ${config[REMOTE]} at ${config[LOCAL]}"

    if ! linger_enabled; then
        log_warn "Linger is off: the service starts only when you log in"
        log_warn "To start it at boot, run: loginctl enable-linger \"\$USER\""
    fi

    __check_manager_env
}

# shellcheck disable=SC2034 # args is filled and read through namerefs
main() {
    local -A options=()
    local -a args=()

    __parse_args options args "$@" || return $?

    if (( options[HELP] )); then
        exec bash "$RCLONEX_CMD/help.sh" service
    fi

    __validate_options options args || return $?
    unit_require_manager || return $?
    __enable "${args[0]}"
}

main "$@"
