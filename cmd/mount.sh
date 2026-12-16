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

# Everything after "--" goes to rclone unchanged (D53).
# shellcheck disable=SC2034 # namerefs write to the caller's arrays
__parse_args() {
    local options_name="$1"
    local args_name="$2"
    local extra_name="$3"
    shift 3

    local -n options_ref="$options_name"
    local -n args_ref="$args_name"
    local -n extra_ref="$extra_name"

    options_ref=(
        [FOREGROUND]=0
        [HELP]=0
    )
    args_ref=()
    extra_ref=()

    while (( $# > 0 )); do
        case "$1" in
            --foreground)
                options_ref[FOREGROUND]=1
                shift
                ;;

            -h | --help)
                options_ref[HELP]=1
                shift
                ;;

            --)
                shift
                extra_ref=("$@")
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

# shellcheck disable=SC2178 # args_ref is a nameref to the caller's array
__validate_options() {
    local args_name="$2"
    local extra_name="$3"
    local -n args_ref="$args_name"
    local -n extra_ref="$extra_name"
    local -A config=()
    local pair
    local arg

    # rclonex chooses background or foreground itself (D55).
    for arg in "${extra_ref[@]}"; do
        if [[ "$arg" == "--daemon" || "$arg" == --daemon=* ]]; then
            log_error "--daemon is set by rclonex: run mount without --foreground for a background mount"

            return 2
        fi
    done

    if (( ${#args_ref[@]} != 1 )); then
        log_error "Specify exactly one pair (see 'rclonex mount --help')"

        return 2
    fi

    pair="${args_ref[0]}"

    if ! pair_exists "$pair"; then
        log_error "Unknown pair: $pair"

        return 2
    fi

    if ! pair_load "$pair" config; then
        log_error "[$pair] invalid, fix it with 'rclonex edit $pair'"

        return 2
    fi

    if [[ -n "${config[SYNC_MODE]}" ]]; then
        log_error "[$pair] is a sync pair (SYNC_MODE=${config[SYNC_MODE]}); mount pairs have no SYNC_MODE"

        return 2
    fi
}

# Checks rclone, the FUSE tools, and the remote before mounting.
__check_tools() {
    local pair="$1"
    local remote="$2"
    local bin=""
    local status=0

    if ! rclone_available; then
        log_error "rclone not found on PATH (see https://rclone.org/install/)"

        return 1
    fi

    if ! fuse_unmount_bin bin; then
        log_error "Neither fusermount3 nor fusermount is installed (install the fuse3 package)"

        return 1
    fi

    rclone_remote_exists "$remote" || status=$?

    if (( status == 2 )); then
        log_error "[$pair] cannot list rclone remotes"

        return 1
    fi

    if (( status != 0 )); then
        log_error "[$pair] remote '$(rclone_remote_name "$remote")' not found in rclone listremotes"

        return 1
    fi
}

# shellcheck disable=SC2034 # arrays are filled and read through namerefs
main() {
    local -A options=()
    local -a args=()
    local -a extra_args=()
    local -A config=()
    local -a rclone_args=()
    local -a pair_args=()
    local -a run_args=()
    local command_line
    local pair
    local state=""

    __parse_args options args extra_args "$@" || return $?

    if (( options[HELP] )); then
        exec bash "$RCLONEX_CMD/help.sh" mount
    fi

    __validate_options options args extra_args || return $?

    pair="${args[0]}"
    pair_load "$pair" config pair_args || return 1
    __check_tools "$pair" "${config[REMOTE]}" || return 1

    # The unit's own ExecStart runs this while the unit is activating (D11).
    if unit_mount_active "$pair" && ! unit_is_self "$pair"; then
        log_error "[$pair] mounted by its service; use 'rclonex service restart|disable $pair'"

        return 1
    fi

    fuse_mount_state "${config[LOCAL]}" state

    if [[ "$state" == "mounted" ]]; then
        log_error "[$pair] LOCAL ${config[LOCAL]} is already a mount point"

        return 1
    fi

    # A stale mount (for example after Ctrl+C on a busy mount) would make
    # every later mount fail, including the service's restarts (D34).
    if [[ "$state" == "stale" ]]; then
        fuse_clear_stale "${config[LOCAL]}" || return 1
    fi

    fuse_prepare_mount_point "${config[LOCAL]}" || return 1
    # RCLONE_ARG first, so the arguments after "--" win for this run (D57).
    run_args=("${pair_args[@]}" "${extra_args[@]}")
    rclone_mount_args config rclone_args run_args

    if (( options[FOREGROUND] )); then
        rclone_command_line rclone_args command_line
        log_info "[$pair] mounting ${config[REMOTE]} at ${config[LOCAL]} (foreground)"
        log_info "[$pair] $command_line"

        # exec keeps the PID, which Type=notify units require.
        exec rclone "${rclone_args[@]}"
    fi

    rclone_args+=(--daemon)
    rclone_command_line rclone_args command_line
    log_info "[$pair] $command_line"

    if ! rclone "${rclone_args[@]}"; then
        log_error "[$pair] rclone mount failed"

        return 1
    fi

    fuse_mount_state "${config[LOCAL]}" state

    if [[ "$state" != "mounted" ]]; then
        log_error "[$pair] rclone returned but ${config[LOCAL]} is not mounted"

        return 1
    fi

    log_success "[$pair] mounted ${config[REMOTE]} at ${config[LOCAL]}"
}

main "$@"
