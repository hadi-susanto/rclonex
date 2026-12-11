#!/usr/bin/env bash
set -euo pipefail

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
# shellcheck source=lib/table.sh
source "$RCLONEX_LIB/table.sh"

# shellcheck disable=SC2034,SC2153 # namerefs write to the caller's arrays
__parse_args() {
    local options_name="$1"
    local args_name="$2"
    shift 2

    local -n options_ref="$options_name"
    local -n args_ref="$args_name"

    options_ref=(
        [CMD]=""
        [HELP]=0
        [PORCELAIN]=0
    )
    args_ref=()

    while (( $# > 0 )); do
        case "$1" in
            enable | disable | status | restart)
                # A pair named like an action goes after "--".
                if [[ -n "${options_ref[CMD]}" ]]; then
                    log_error "Only one action is allowed: ${options_ref[CMD]} or $1"

                    return 2
                fi

                options_ref[CMD]="$1"
                shift
                ;;

            --porcelain)
                options_ref[PORCELAIN]=1
                shift
                ;;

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
                if [[ -z "${options_ref[CMD]}" ]]; then
                    log_error "Unknown action: $1 (enable, disable, status, or restart)"

                    return 2
                fi

                args_ref+=("$1")
                shift
                ;;
        esac
    done
}

# shellcheck disable=SC2178 # namerefs to the caller's arrays
__validate_options() {
    local options_name="$1"
    local args_name="$2"
    local -n options_ref="$options_name"
    local -n args_ref="$args_name"
    local -A config=()
    local action="${options_ref[CMD]}"
    local pair="${args_ref[0]:-}"

    if [[ -z "$action" ]]; then
        log_error "Specify an action: enable, disable, status, or restart (see 'rclonex service --help')"

        return 2
    fi

    if (( ${#args_ref[@]} > 1 )); then
        log_error "service $action takes one pair: ${args_ref[*]}"

        return 2
    fi

    if (( options_ref[PORCELAIN] )) && [[ "$action" != "status" ]]; then
        log_error "--porcelain only applies to 'service status'"

        return 2
    fi

    if [[ "$action" != "status" && -z "$pair" ]]; then
        log_error "service $action needs a pair"

        return 2
    fi

    if [[ -n "$pair" ]] && ! pair_valid_id "$pair"; then
        log_error "Invalid pair ID: $pair"

        return 2
    fi

    if [[ "$action" != "enable" && "$action" != "restart" ]]; then
        return 0
    fi

    if ! pair_exists "$pair"; then
        log_error "Unknown pair: $pair"

        return 2
    fi

    if ! pair_load "$pair" config; then
        log_error "[$pair] invalid, fix it with 'rclonex edit $pair'"

        return 2
    fi

    if [[ -n "${config[SYNC_MODE]}" ]]; then
        log_error "[$pair] is a sync pair (SYNC_MODE=${config[SYNC_MODE]}); only mount pairs run as services"

        return 2
    fi
}

__journal_hint() {
    local pair="$1"

    log_info "[$pair] see 'journalctl --user -u $(unit_name "$pair")' for details"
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
        __journal_hint "$pair"

        return 1
    fi

    log_success "[$pair] service enabled: ${config[REMOTE]} at ${config[LOCAL]}"

    if ! linger_enabled; then
        log_warn "Linger is off: the service starts only when you log in"
        log_warn "To start it at boot, run: loginctl enable-linger \"\$USER\""
    fi

    __check_manager_env
}

__disable() {
    local pair="$1"
    local file

    file="$(unit_path "$pair")"

    if [[ ! -e "$file" && ! -L "$file" ]]; then
        log_info "[$pair] service not enabled"

        return 0
    fi

    if [[ -L "$file" ]] || ! unit_is_managed "$file"; then
        log_error "$file is not managed by rclonex; not touching it"

        return 1
    fi

    # Keep the unit when stopping fails, so a running mount keeps it (D16).
    if ! unit_disable_now "$pair"; then
        log_error "[$pair] systemctl --user disable --now $(unit_name "$pair") failed; the unit is kept"
        log_info "[$pair] files may still be open in the mount; close them and retry"
        __journal_hint "$pair"

        return 1
    fi

    unit_remove "$pair" || return 1
    log_success "[$pair] service disabled and removed"
}

__restart() {
    local pair="$1"
    local file

    file="$(unit_path "$pair")"

    if [[ -L "$file" ]] || ! unit_is_managed "$file"; then
        log_error "[$pair] has no rclonex service; run 'rclonex service enable $pair'"

        return 1
    fi

    if ! unit_restart "$pair"; then
        log_error "[$pair] systemctl --user restart $(unit_name "$pair") failed"
        __journal_hint "$pair"

        return 1
    fi

    log_success "[$pair] service restarted"
}

# Prints the state of one unit file as a tab-separated row.
__status_row() {
    local file="$1"
    local pair
    local managed="no"
    local pair_state="orphan"
    local -A state=()
    local -A config=()

    pair="$(unit_pair_name "$file")"

    if [[ ! -L "$file" ]] && unit_is_managed "$file"; then
        managed="yes"
    fi

    if pair_exists "$pair"; then
        pair_state="invalid"

        if pair_load "$pair" config 2>/dev/null; then
            pair_state="ok"
        fi
    fi

    unit_state "$pair" state
    printf '%s\t%s\t%s\t%s\t%s\n' "$pair" "${state[ENABLED]}" "${state[ACTIVE]}" "$pair_state" "$managed"
}

__status() {
    local pair="$1"
    local porcelain="$2"
    local -a files=()
    local -a rows=()
    local file

    if [[ -n "$pair" ]]; then
        file="$(unit_path "$pair")"

        if [[ -e "$file" || -L "$file" ]]; then
            files=("$file")
        fi
    else
        unit_list_files files
    fi

    if (( ${#files[@]} == 0 )); then
        log_info "No rclonex services${pair:+ for $pair} (see 'rclonex service enable')"

        return 0
    fi

    for file in "${files[@]}"; do
        if (( porcelain )); then
            __status_row "$file"
        else
            rows+=("$(__status_row "$file")")
        fi
    done

    if (( ! porcelain )); then
        table_render $'PAIR\tENABLED\tACTIVE\tPAIR FILE\tMANAGED' "${rows[@]}"
    fi
}

# shellcheck disable=SC2034 # args is filled and read through namerefs
main() {
    local -A options=()
    local -a args=()
    local pair

    __parse_args options args "$@" || return $?

    if (( options[HELP] )); then
        exec bash "$RCLONEX_CMD/help.sh" service
    fi

    __validate_options options args || return $?

    pair="${args[0]:-}"

    if ! unit_manager_available; then
        log_error "Cannot reach the systemd user manager (systemctl --user); log in to a session, or enable linger for SSH use"

        return 1
    fi

    case "${options[CMD]}" in
        enable)
            __enable "$pair"
            ;;

        disable)
            __disable "$pair"
            ;;

        restart)
            __restart "$pair"
            ;;

        status)
            __status "$pair" "${options[PORCELAIN]}"
            ;;
    esac
}

main "$@"
