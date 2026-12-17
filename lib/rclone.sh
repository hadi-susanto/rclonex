#!/usr/bin/env bash

if [[ -n "${__RCLONEX_RCLONE_LOADED:-}" ]]; then
    return 0
fi

readonly __RCLONEX_RCLONE_LOADED=1

# shellcheck source=lib/log.sh
source "$RCLONEX_LIB/log.sh"

# Output of `rclone listremotes`, one "name:" per line; set on first use.
__rclone_remotes_cache=""
__rclone_remotes_cached=0

##
# rclone_available
#
# Returns:
#   1 when rclone is not on PATH.
#
rclone_available() {
    command -v rclone > /dev/null 2>&1
}

##
# rclone_run <arg>...
#
# Runs rclone and waits for it, passing SIGTERM on to it (D85), so
# `kill <pid>` on the calling script stops rclone too instead of leaving it
# running as an orphan. SIGINT is not passed on: Ctrl+C already reaches
# rclone from the terminal, and a second signal right after the first can
# kill rclone before it cleans up. Both are trapped, so the script survives
# and gets rclone's status. rclone runs as a background child, because Bash
# cannot run a trap while it waits for a foreground one; it gets SIGINT
# back (background children start with it ignored), stays in the caller's
# process group, and keeps the caller's stdin. The caller's INT/TERM traps
# are restored before returning.
#
# Parameters:
#   arg    rclone arguments, passed unchanged.
#
# Returns:
#   rclone's exit status: 130 or 143 when SIGINT or SIGTERM stopped it.
#
rclone_run() {
    local __rclone_run_pid=""
    local __rclone_run_caught=0
    local saved_traps
    local status=0
    local final_status=0

    saved_traps="$(trap -p INT TERM)"
    trap '__rclone_run_caught=1' INT
    trap '__rclone_run_caught=1; [[ -z "$__rclone_run_pid" ]] || kill -TERM "$__rclone_run_pid" 2>/dev/null || true' TERM

    ( trap - INT QUIT; exec rclone "$@" ) <&0 &
    __rclone_run_pid=$!

    # A trapped signal ends `wait` early while rclone still cleans up, so
    # wait again until rclone itself has exited.
    while true; do
        __rclone_run_caught=0
        status=0
        wait "$__rclone_run_pid" || status=$?

        if (( ! __rclone_run_caught )); then
            break
        fi

        if ! kill -0 "$__rclone_run_pid" 2>/dev/null; then
            # Gone: collect its status, unless the wait above already did
            # (the signal came just after it returned; 127 = nothing left).
            final_status=0
            wait "$__rclone_run_pid" || final_status=$?

            if (( final_status != 127 )); then
                status="$final_status"
            fi

            break
        fi
    done

    trap - INT TERM
    eval "$saved_traps"

    return "$status"
}

##
# rclone_version <result_name>
#
# Reads the rclone version, such as 1.68.2, from the first line of
# `rclone version`.
#
# Parameters:
#   result_name    Name of the variable that receives the version.
#
# Returns:
#   1 when rclone is missing, fails, or prints an unknown format.
#
# shellcheck disable=SC2034 # version_ref writes to the caller's variable
rclone_version() {
    local result_name="$1"
    local -n version_ref="$result_name"
    local version_output
    local version_line

    rclone_available || return 1
    version_output="$(rclone version 2>/dev/null)" || return 1
    version_line="${version_output%%$'\n'*}"

    if [[ ! "$version_line" =~ ^rclone\ v([0-9]+\.[0-9]+[^[:space:]]*) ]]; then
        return 1
    fi

    version_ref="${BASH_REMATCH[1]}"
}

##
# rclone_remote_name <remote>
#
# Parameters:
#   remote    Remote and path, such as onedrive:Documents.
#
# Output:
#   Prints the remote name, the part before the first ":" (onedrive).
#
rclone_remote_name() {
    local remote="$1"

    printf '%s\n' "${remote%%:*}"
}

##
# rclone_remote_exists <remote>
#
# Checks that the remote's name is configured in rclone. The listing runs
# once per process and is cached.
#
# Parameters:
#   remote    Remote and path, such as onedrive:Documents.
#
# Returns:
#   1 when the remote is not configured.
#   2 when rclone is missing or `rclone listremotes` fails.
#
rclone_remote_exists() {
    local remote="$1"
    local name
    local line

    if (( ! __rclone_remotes_cached )); then
        rclone_available || return 2
        __rclone_remotes_cache="$(rclone listremotes 2>/dev/null)" || return 2
        __rclone_remotes_cached=1
    fi

    name="$(rclone_remote_name "$remote")"

    while IFS= read -r line; do
        if [[ "$line" == "$name:" ]]; then
            return 0
        fi
    done <<< "$__rclone_remotes_cache"

    return 1
}

##
# rclone_remote_reachable <remote>
#
# Lists the top level of the remote's root with short timeouts. The root is
# used so that a push-direction target folder that does not exist yet still
# counts as reachable. Output is discarded.
#
# Parameters:
#   remote    Remote and path, such as onedrive:Documents.
#
# Returns:
#   rclone's non-zero status when the remote cannot be listed: 130 or 143
#   when SIGINT or SIGTERM stopped the check (rclone_run).
#
rclone_remote_reachable() {
    local remote="$1"
    local name

    name="$(rclone_remote_name "$remote")"

    rclone_run lsf --max-depth 1 --dirs-only --contimeout 15s --timeout 30s \
        --retries 1 --low-level-retries 1 "$name:" > /dev/null 2>&1
}

##
# rclone_sync_args <config_name> <dry_run> <resync> <args_name> [extra_name]
#
# Builds the rclone arguments that sync one loaded pair:
#   push       sync LOCAL REMOTE
#   pull       sync REMOTE LOCAL
#   bisync     bisync LOCAL REMOTE
#   copy-push  copy LOCAL REMOTE
#   copy-pull  copy REMOTE LOCAL
#   move-push  move LOCAL REMOTE
#   move-pull  move REMOTE LOCAL
# then --filter-from FILE, --dry-run, and --resync (bisync only), in that
# order, each only when it applies, and the extra arguments last.
#
# Parameters:
#   config_name    Name of the associative array filled by pair_load.
#   dry_run        1 to add --dry-run, 0 otherwise.
#   resync         1 to add --resync (bisync only), 0 otherwise.
#   args_name      Name of the indexed array that receives the arguments.
#   extra_name     Optional name of an indexed array of extra rclone
#                  arguments, appended unchanged.
#
# Returns:
#   1 when SYNC_MODE is empty or unknown.
#
# shellcheck disable=SC2034 # sync_args_ref writes to the caller's array
rclone_sync_args() {
    local config_name="$1"
    local dry_run="$2"
    local resync="$3"
    local args_name="$4"
    local extra_name="${5:-}"
    local -n sync_config_ref="$config_name"
    local -n sync_args_ref="$args_name"
    local sync_mode="${sync_config_ref[SYNC_MODE]:-}"
    local sync_local="${sync_config_ref[LOCAL]}"
    local sync_remote="${sync_config_ref[REMOTE]}"
    local sync_filter="${sync_config_ref[FILTER_FROM]:-}"

    case "$sync_mode" in
        push)
            sync_args_ref=(sync "$sync_local" "$sync_remote")
            ;;

        pull)
            sync_args_ref=(sync "$sync_remote" "$sync_local")
            ;;

        bisync)
            sync_args_ref=(bisync "$sync_local" "$sync_remote")
            ;;

        copy-push | move-push)
            sync_args_ref=("${sync_mode%-push}" "$sync_local" "$sync_remote")
            ;;

        copy-pull | move-pull)
            sync_args_ref=("${sync_mode%-pull}" "$sync_remote" "$sync_local")
            ;;

        *)
            return 1
            ;;
    esac

    if [[ -n "$sync_filter" ]]; then
        sync_args_ref+=(--filter-from "$sync_filter")
    fi

    if (( dry_run )); then
        sync_args_ref+=(--dry-run)
    fi

    if (( resync )) && [[ "$sync_mode" == "bisync" ]]; then
        sync_args_ref+=(--resync)
    fi

    if [[ -n "$extra_name" ]]; then
        local -n sync_extra_ref="$extra_name"
        sync_args_ref+=("${sync_extra_ref[@]}")
    fi
}

##
# rclone_mount_args <config_name> <args_name> [extra_name]
#
# Builds the rclone arguments that mount one loaded pair:
#   mount REMOTE LOCAL --vfs-cache-mode M --cache-dir D
#         --vfs-cache-max-size S --vfs-cache-max-age A
#         [--volname V --devname V] [--filter-from F] [EXTRA...]
# MOUNT_VOL_NAME sets both names: --devname shows in the mount table on
# Linux, --volname only works on macOS and Windows. The caller adds --daemon
# for a background mount, after the extra arguments.
#
# Parameters:
#   config_name    Name of the associative array filled by pair_load.
#   args_name      Name of the indexed array that receives the arguments.
#   extra_name     Optional name of an indexed array of extra rclone
#                  arguments, appended unchanged.
#
# shellcheck disable=SC2034 # mount_args_ref writes to the caller's array
rclone_mount_args() {
    local config_name="$1"
    local args_name="$2"
    local extra_name="${3:-}"
    local -n mount_config_ref="$config_name"
    local -n mount_args_ref="$args_name"

    mount_args_ref=(
        mount "${mount_config_ref[REMOTE]}" "${mount_config_ref[LOCAL]}"
        --vfs-cache-mode "${mount_config_ref[MOUNT_CACHE_MODE]}"
        --cache-dir "${mount_config_ref[MOUNT_CACHE_DIR]}"
        --vfs-cache-max-size "${mount_config_ref[MOUNT_CACHE_MAX_SIZE]}"
        --vfs-cache-max-age "${mount_config_ref[MOUNT_CACHE_MAX_AGE]}"
    )

    if [[ -n "${mount_config_ref[MOUNT_VOL_NAME]:-}" ]]; then
        mount_args_ref+=(
            --volname "${mount_config_ref[MOUNT_VOL_NAME]}"
            --devname "${mount_config_ref[MOUNT_VOL_NAME]}"
        )
    fi

    if [[ -n "${mount_config_ref[FILTER_FROM]:-}" ]]; then
        mount_args_ref+=(--filter-from "${mount_config_ref[FILTER_FROM]}")
    fi

    if [[ -n "$extra_name" ]]; then
        local -n mount_extra_ref="$extra_name"
        mount_args_ref+=("${mount_extra_ref[@]}")
    fi
}

##
# rclone_command_line <args_name> <result_name>
#
# Formats an rclone command for logs: "rclone" followed by each argument
# quoted with printf %q, so the line can be copied into a shell.
#
# Parameters:
#   args_name      Name of the indexed array of rclone arguments.
#   result_name    Name of the variable that receives the command line.
#
# shellcheck disable=SC2034 # line_ref writes to the caller's variable
rclone_command_line() {
    local args_name="$1"
    local result_name="$2"
    local -n line_args_ref="$args_name"
    local -n line_ref="$result_name"
    local quoted=""

    if (( ${#line_args_ref[@]} > 0 )); then
        printf -v quoted ' %q' "${line_args_ref[@]}"
    fi

    line_ref="rclone$quoted"
}
