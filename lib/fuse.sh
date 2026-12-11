#!/usr/bin/env bash

if [[ -n "${__RCLONEX_FUSE_LOADED:-}" ]]; then
    return 0
fi

readonly __RCLONEX_FUSE_LOADED=1

# shellcheck source=lib/log.sh
source "$RCLONEX_LIB/log.sh"

##
# fuse_unmount_bin <result_name>
#
# Finds the FUSE unmount tool: fusermount3, else fusermount.
#
# Parameters:
#   result_name    Name of the variable that receives the command name.
#
# Returns:
#   1 when neither is on PATH.
#
# shellcheck disable=SC2034 # bin_ref writes to the caller's variable
fuse_unmount_bin() {
    local result_name="$1"
    local -n bin_ref="$result_name"
    local candidate

    for candidate in fusermount3 fusermount; do
        if command -v "$candidate" > /dev/null 2>&1; then
            bin_ref="$candidate"

            return 0
        fi
    done

    return 1
}

##
# fuse_mount_state <dir> <result_name>
#
# Tells a live mount from a stale one (D33). A stale mount is still in the
# mount table, but its rclone process is gone, so every access (including
# mountpoint's stat) fails with "Transport endpoint is not connected".
#
# Parameters:
#   dir            Absolute directory to check.
#   result_name    Name of the variable that receives "mounted" (mountpoint
#                  -q succeeds), "stale" (it fails, but dir is in
#                  ${RCLONEX_MOUNTINFO_FILE:-/proc/self/mountinfo}), or "none".
#
# shellcheck disable=SC2034 # mount_state_ref writes to the caller's variable
fuse_mount_state() {
    local dir="$1"
    local result_name="$2"
    local -n mount_state_ref="$result_name"

    if mountpoint -q -- "$dir" 2>/dev/null; then
        mount_state_ref="mounted"
    elif __fuse_in_mount_table "$dir"; then
        mount_state_ref="stale"
    else
        mount_state_ref="none"
    fi
}

##
# fuse_is_mounted <dir>
#
# Parameters:
#   dir    Directory to check.
#
# Returns:
#   1 when dir is neither a live nor a stale mount point.
#
fuse_is_mounted() {
    local dir="$1"
    local state=""

    fuse_mount_state "$dir" state
    [[ "$state" != "none" ]]
}

# Succeeds when dir is a mount point in the mount table. The parent is
# resolved instead of dir, because dir itself cannot be stat'ed when stale;
# the table escapes \, space, tab, and newline as octal.
__fuse_in_mount_table() {
    local dir="$1"
    local table="${RCLONEX_MOUNTINFO_FILE:-/proc/self/mountinfo}"
    local parent
    local wanted
    local point

    while [[ "$dir" == */ && "$dir" != "/" ]]; do
        dir="${dir%/}"
    done

    if parent="$(readlink -f -- "${dir%/*}/" 2>/dev/null)" && [[ -n "${dir##*/}" ]]; then
        dir="${parent%/}/${dir##*/}"
    fi

    wanted="${dir//\\/\\134}"
    wanted="${wanted// /\\040}"
    wanted="${wanted//$'\t'/\\011}"
    wanted="${wanted//$'\n'/\\012}"

    [[ -r "$table" ]] || return 1

    while read -r _ _ _ _ point _; do
        if [[ "$point" == "$wanted" ]]; then
            return 0
        fi
    done < "$table"

    return 1
}

##
# fuse_clear_stale <dir>
#
# Unmounts a stale mount (D34): `-u`, then `-uz` when it is still busy. A
# lazy unmount is safe only here, because no rclone process is left with
# writes to flush; live mounts go through fuse_unmount.
#
# Parameters:
#   dir    Absolute path of the stale mount point.
#
# Returns:
#   1 when no unmount tool is found or both unmounts fail (logged).
#
fuse_clear_stale() {
    local dir="$1"
    local bin=""

    if ! fuse_unmount_bin bin; then
        log_error "Neither fusermount3 nor fusermount is installed"

        return 1
    fi

    if ! "$bin" -u "$dir" 2>/dev/null && ! "$bin" -uz "$dir"; then
        log_error "Cannot clear the stale mount at $dir"

        return 1
    fi

    log_warn "Cleared a stale mount at $dir (rclone was no longer running)"
}

##
# fuse_prepare_mount_point <dir>
#
# Makes sure dir is an empty directory, creating it when missing. A
# non-empty mount point is refused, because rclone mount fails on it.
#
# Parameters:
#   dir    Absolute path of the mount point.
#
# Returns:
#   1 when dir cannot be created, is not a directory, or is not empty
#   (logged).
#
fuse_prepare_mount_point() {
    local dir="$1"

    if [[ ! -e "$dir" && ! -L "$dir" ]]; then
        if ! mkdir -p -- "$dir"; then
            log_error "Cannot create mount point $dir"

            return 1
        fi

        log_info "Created mount point $dir"
    fi

    if [[ ! -d "$dir" ]]; then
        log_error "Mount point $dir is not a directory"

        return 1
    fi

    if [[ -n "$(find "$dir" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null)" ]]; then
        log_error "Mount point $dir is not empty"

        return 1
    fi
}

##
# fuse_unmount <dir>
#
# Unmounts a FUSE mount with `fusermount3 -u` (or `fusermount -u`). Never
# falls back to a lazy unmount.
#
# Parameters:
#   dir    Absolute path of the mount point.
#
# Returns:
#   1 when no unmount tool is found or the unmount fails.
#
fuse_unmount() {
    local dir="$1"
    local bin=""

    if ! fuse_unmount_bin bin; then
        log_error "Neither fusermount3 nor fusermount is installed"

        return 1
    fi

    # No "--": fusermount does not accept it, and dir is always absolute.
    "$bin" -u "$dir" || return 1
}
