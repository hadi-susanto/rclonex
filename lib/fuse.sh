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
# fuse_is_mounted <dir>
#
# Parameters:
#   dir    Directory to check.
#
# Returns:
#   1 when dir is not a mount point (or mountpoint is missing).
#
fuse_is_mounted() {
    local dir="$1"

    mountpoint -q -- "$dir" 2>/dev/null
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
