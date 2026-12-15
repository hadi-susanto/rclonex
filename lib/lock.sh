#!/usr/bin/env bash

if [[ -n "${__RCLONEX_LOCK_LOADED:-}" ]]; then
    return 0
fi

readonly __RCLONEX_LOCK_LOADED=1

# shellcheck source=lib/log.sh
source "$RCLONEX_LIB/log.sh"

##
# lock_dir
#
# Output:
#   Prints $RCLONEX_LOCK_DIR, else $XDG_RUNTIME_DIR/rclonex when
#   XDG_RUNTIME_DIR is set, else
#   ${XDG_STATE_HOME:-$HOME/.local/state}/rclonex/locks (D68).
#
lock_dir() {
    if [[ -n "${RCLONEX_LOCK_DIR:-}" ]]; then
        printf '%s\n' "$RCLONEX_LOCK_DIR"

        return 0
    fi

    if [[ -n "${XDG_RUNTIME_DIR:-}" ]]; then
        printf '%s/rclonex\n' "$XDG_RUNTIME_DIR"

        return 0
    fi

    printf '%s/rclonex/locks\n' "${XDG_STATE_HOME:-$HOME/.local/state}"
}

##
# lock_path <name>
#
# Parameters:
#   name    Lock name, such as sync-<pair>.
#
# Output:
#   Prints the lock file path, <lock_dir>/<name>.lock.
#
lock_path() {
    local name="$1"

    printf '%s/%s.lock\n' "$(lock_dir)" "$name"
}

##
# lock_acquire <name> <fd_name> <holder_name>
#
# Takes an exclusive lock without waiting (flock -n). The lock belongs to
# the open file descriptor, not to the file: it lasts until every process
# holding the descriptor (children included) has ended, and the kernel
# releases it even after kill -9. A left-over file never blocks anything.
#
# Parameters:
#   name           Lock name, such as sync-<pair>.
#   fd_name        Name of the variable that receives the file descriptor;
#                  pass it to lock_release.
#   holder_name    Name of the variable that receives the PID written by the
#                  holder when the lock is taken (empty when unreadable).
#
# Returns:
#   1 when another process holds the lock (not logged).
#   2 when flock is missing or the lock file cannot be created (logged).
#
# shellcheck disable=SC2034 # acquire_fd_ref and acquire_holder_ref write to the caller's variables
lock_acquire() {
    local name="$1"
    local fd_name="$2"
    local holder_name="$3"
    local -n acquire_fd_ref="$fd_name"
    local -n acquire_holder_ref="$holder_name"
    local acquire_dir
    local acquire_file
    local acquire_fd
    local acquire_holder=""

    acquire_holder_ref=""

    if ! command -v flock > /dev/null 2>&1; then
        log_error "flock not found (util-linux); cannot lock $name"

        return 2
    fi

    acquire_dir="$(lock_dir)"
    acquire_file="$acquire_dir/$name.lock"

    if [[ ! -d "$acquire_dir" ]] && ! { mkdir -p -- "$acquire_dir" && chmod 0700 -- "$acquire_dir"; }; then
        log_error "Cannot create the lock directory $acquire_dir"

        return 2
    fi

    if ! { exec {acquire_fd}>>"$acquire_file"; } 2>/dev/null; then
        log_error "Cannot open the lock file $acquire_file"

        return 2
    fi

    if ! flock -n "$acquire_fd"; then
        IFS= read -r acquire_holder < "$acquire_file" || true

        if [[ "$acquire_holder" =~ ^[0-9]+$ ]]; then
            acquire_holder_ref="$acquire_holder"
        fi

        exec {acquire_fd}>&-

        return 1
    fi

    if ! printf '%s\n' "$$" > "$acquire_file"; then
        exec {acquire_fd}>&-
        log_error "Cannot write the lock file $acquire_file"

        return 2
    fi

    acquire_fd_ref="$acquire_fd"
}

##
# lock_release <fd>
#
# Closes a descriptor from lock_acquire, which releases the lock once no
# child still holds it. The file stays.
#
# Parameters:
#   fd    File descriptor number.
#
lock_release() {
    local release_fd="$1"

    exec {release_fd}>&-
}
