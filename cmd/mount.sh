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

# shellcheck disable=SC2034 # namerefs write to the caller's arrays
__parse_args() {
    local options_name="$1"
    local args_name="$2"
    shift 2

    local -n options_ref="$options_name"
    local -n args_ref="$args_name"

    options_ref=(
        [FOREGROUND]=0
        [HELP]=0
    )
    args_ref=()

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

# shellcheck disable=SC2178 # args_ref is a nameref to the caller's array
__validate_options() {
    local args_name="$2"
    local -n args_ref="$args_name"
    local -A config=()
    local pair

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

# Makes sure dir is an empty directory, creating it when missing (D8).
__prepare_mount_point() {
    local pair="$1"
    local dir="$2"

    if [[ ! -e "$dir" && ! -L "$dir" ]]; then
        if ! mkdir -p -- "$dir"; then
            log_error "[$pair] cannot create LOCAL $dir"

            return 1
        fi

        log_info "[$pair] created LOCAL $dir"
    fi

    if [[ ! -d "$dir" ]]; then
        log_error "[$pair] LOCAL $dir is not a directory"

        return 1
    fi

    if [[ -n "$(find "$dir" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null)" ]]; then
        log_error "[$pair] LOCAL $dir is not empty; a mount point must be empty"

        return 1
    fi
}

# shellcheck disable=SC2034 # arrays are filled and read through namerefs
main() {
    local -A options=()
    local -a args=()
    local -A config=()
    local -a rclone_args=()
    local pair

    __parse_args options args "$@" || return $?

    if (( options[HELP] )); then
        exec bash "$RCLONEX_CMD/help.sh" mount
    fi

    __validate_options options args || return $?

    pair="${args[0]}"
    pair_load "$pair" config || return 1
    __check_tools "$pair" "${config[REMOTE]}" || return 1

    if fuse_is_mounted "${config[LOCAL]}"; then
        log_error "[$pair] LOCAL ${config[LOCAL]} is already a mount point"

        return 1
    fi

    __prepare_mount_point "$pair" "${config[LOCAL]}" || return 1
    rclone_mount_args config rclone_args

    if (( options[FOREGROUND] )); then
        log_info "[$pair] mounting ${config[REMOTE]} at ${config[LOCAL]} (foreground)"

        # exec keeps the PID, which Type=notify units require.
        exec rclone "${rclone_args[@]}"
    fi

    if ! rclone "${rclone_args[@]}" --daemon; then
        log_error "[$pair] rclone mount failed"

        return 1
    fi

    if ! fuse_is_mounted "${config[LOCAL]}"; then
        log_error "[$pair] rclone returned but ${config[LOCAL]} is not mounted"

        return 1
    fi

    log_success "[$pair] mounted ${config[REMOTE]} at ${config[LOCAL]}"
}

main "$@"
