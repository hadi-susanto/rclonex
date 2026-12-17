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
# shellcheck source=lib/prompt.sh
source "$RCLONEX_LIB/prompt.sh"
# shellcheck source=lib/lock.sh
source "$RCLONEX_LIB/lock.sh"

# Positional pairs are collected once each, in the order first given.
# Everything after "--" goes to rclone unchanged (D53).
# shellcheck disable=SC2034,SC2153 # namerefs write to the caller's arrays
__parse_args() {
    local options_name="$1"
    local args_name="$2"
    local extra_name="$3"
    shift 3

    local -n options_ref="$options_name"
    local -n args_ref="$args_name"
    local -n extra_ref="$extra_name"
    local -A seen=()

    options_ref=(
        [DRY_RUN]=0
        [HELP]=0
        [RESYNC]=0
        [YES]=0
    )
    args_ref=()
    extra_ref=()

    while (( $# > 0 )); do
        case "$1" in
            --dry-run)
                options_ref[DRY_RUN]=1
                shift
                ;;

            --resync)
                options_ref[RESYNC]=1
                shift
                ;;

            -y | --yes)
                options_ref[YES]=1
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
                if [[ -z "${seen[$1]:-}" ]]; then
                    seen[$1]=1
                    args_ref+=("$1")
                fi

                shift
                ;;
        esac
    done
}

# Returns 0 when any of the pairs deletes files: push and pull on the
# destination, move-push and move-pull on the source. Pairs must already be
# validated.
__has_destructive_pair() {
    local pair
    local -A config=()
    local -A info=()

    for pair in "$@"; do
        pair_load "$pair" config 2>/dev/null || continue
        pair_sync_mode_info "${config[SYNC_MODE]}" info || continue

        if [[ "${info[DELETES]}" != "none" ]]; then
            return 0
        fi
    done

    return 1
}

__needs_confirmation() {
    local options_name="$1"
    shift
    local -n confirm_options_ref="$options_name"

    if (( confirm_options_ref[YES] || confirm_options_ref[DRY_RUN] )); then
        return 1
    fi

    __has_destructive_pair "$@"
}

# shellcheck disable=SC2178 # namerefs to the caller's arrays
__validate_options() {
    local options_name="$1"
    local args_name="$2"
    local -n options_ref="$options_name"
    local -n args_ref="$args_name"
    local -A config=()
    local -a not_bisync=()
    local pair
    local modes
    local failed=0

    printf -v modes '%s, ' "${PAIR_SYNC_MODES[@]}"

    if (( ${#args_ref[@]} == 0 )); then
        log_error "Specify at least one pair (see 'rclonex sync --help')"

        return 2
    fi

    for pair in "${args_ref[@]}"; do
        if ! pair_exists "$pair"; then
            log_error "Unknown pair: $pair"
            failed=1
            continue
        fi

        if ! pair_load "$pair" config; then
            log_error "[$pair] invalid, fix it with 'rclonex edit $pair'"
            failed=1
            continue
        fi

        if [[ -z "${config[SYNC_MODE]}" ]]; then
            log_error "[$pair] SYNC_MODE is not set (${modes%, }; see 'rclonex edit $pair')"
            failed=1
            continue
        fi

        if [[ "${config[SYNC_MODE]}" != "bisync" ]]; then
            not_bisync+=("$pair")
        fi
    done

    if (( failed )); then
        return 2
    fi

    if (( options_ref[RESYNC] && ${#not_bisync[@]} > 0 )); then
        log_error "--resync applies only to bisync pairs: ${not_bisync[*]}"

        return 2
    fi

    if [[ ! -t 0 ]] && __needs_confirmation "$options_name" "${args_ref[@]}"; then
        log_error "Confirmation required: run in a terminal or pass --yes"

        return 2
    fi
}

# Prints the sync plan to stderr: one aligned line per pair, then the full
# rclone command, indented (D56), with the pair's RCLONE_ARG values and the
# arguments after "--".
# shellcheck disable=SC2034 # command_args and run_args are used through namerefs
__print_plan() {
    local options_name="$1"
    local extra_name="$2"
    shift 2
    local -n plan_options_ref="$options_name"
    local -n plan_extra_ref="$extra_name"
    local -a pairs=("$@")
    local -a sides=()
    local -a command_args=()
    local -a pair_args=()
    local -a run_args=()
    local command_line
    local -A config=()
    local -A info=()
    local pair
    local mode
    local from
    local to
    local arrow
    local note
    local width_pair=0
    local width_mode=0
    local width_from=0
    local index

    for pair in "${pairs[@]}"; do
        pair_load "$pair" config
        pair_sync_mode_info "${config[SYNC_MODE]}" info

        if [[ "${info[DIRECTION]}" == "pull" ]]; then
            sides+=("${config[REMOTE]}" "${config[LOCAL]}")
        else
            sides+=("${config[LOCAL]}" "${config[REMOTE]}")
        fi

        if (( ${#pair} > width_pair )); then
            width_pair=${#pair}
        fi

        if (( ${#config[SYNC_MODE]} > width_mode )); then
            width_mode=${#config[SYNC_MODE]}
        fi

        index=$(( ${#sides[@]} - 2 ))

        if (( ${#sides[index]} > width_from )); then
            width_from=${#sides[index]}
        fi
    done

    index=0

    for pair in "${pairs[@]}"; do
        pair_load "$pair" config pair_args
        run_args=("${pair_args[@]}" "${plan_extra_ref[@]}")
        mode="${config[SYNC_MODE]}"
        pair_sync_mode_info "$mode" info
        from="${sides[index]}"
        to="${sides[index + 1]}"
        index=$(( index + 2 ))
        arrow="→"
        note=""

        # ⇄ is missing from many terminal fonts, and its wider fallback
        # glyph covers the next space.
        if [[ "${info[DIRECTION]}" == "both" ]]; then
            arrow="↔"
        fi

        case "${info[DELETES]}" in
            dest)
                note="  (deletes extra files on $to)"
                ;;

            source)
                note="  (deletes moved files from $from)"
                ;;
        esac

        printf '  %-*s  %-*s  %-*s  %s  %s%s\n' "$width_pair" "$pair" "$width_mode" "$mode" "$width_from" "$from" "$arrow" "$to" "$note" >&2

        rclone_sync_args config "${plan_options_ref[DRY_RUN]}" "${plan_options_ref[RESYNC]}" command_args run_args
        rclone_command_line command_args command_line
        printf '    %s\n' "$command_line" >&2
    done
}

# Returns 0 for status 130 (SIGINT) or 143 (SIGTERM): rclone was stopped by
# a signal, which stops the whole sync (D85).
__interrupted() {
    local status="$1"

    (( status == 130 || status == 143 ))
}

# Syncs one pair, passing its RCLONE_ARG values, then the arguments after
# "--", last (D57). Returns 1 when it fails (the reason is logged),
# and 130 or 143 when it was interrupted (D85).
# shellcheck disable=SC2034,SC2178 # namerefs to the caller's arrays; run_args is read by name
__sync_pair() {
    local options_name="$1"
    local extra_name="$2"
    local pair="$3"
    local -n sync_options_ref="$options_name"
    local -n sync_extra_ref="$extra_name"
    local -A config=()
    local -A info=()
    local -a rclone_args=()
    local -a pair_args=()
    local -a run_args=()
    local command_line
    local name
    local mode
    local arrow="→"
    local status=0

    pair_load "$pair" config pair_args || return 1
    run_args=("${pair_args[@]}" "${sync_extra_ref[@]}")
    mode="${config[SYNC_MODE]}"
    pair_sync_mode_info "$mode" info || return 1
    name="$(rclone_remote_name "${config[REMOTE]}")"

    # Syncing through a mount would sync the remote with itself (D13).
    if fuse_is_mounted "${config[LOCAL]}"; then
        log_error "[$pair] LOCAL ${config[LOCAL]} is a mount point; sync pairs and mount pairs must not share LOCAL"

        return 1
    fi

    rclone_remote_exists "${config[REMOTE]}" || status=$?

    if (( status == 2 )); then
        log_error "[$pair] cannot list rclone remotes"

        return 1
    fi

    if (( status != 0 )); then
        log_error "[$pair] remote '$name' not found in rclone listremotes"

        return 1
    fi

    status=0
    rclone_remote_reachable "${config[REMOTE]}" || status=$?

    if __interrupted "$status"; then
        log_warn "[$pair] interrupted"

        return "$status"
    fi

    if (( status != 0 )); then
        log_error "[$pair] remote '$name' unreachable"

        return 1
    fi

    # A pull-direction run creates a missing LOCAL.
    if [[ "${info[DIRECTION]}" != "pull" && ! -d "${config[LOCAL]}" ]]; then
        log_error "[$pair] LOCAL ${config[LOCAL]} is not a directory"

        return 1
    fi

    rclone_sync_args config "${sync_options_ref[DRY_RUN]}" "${sync_options_ref[RESYNC]}" rclone_args run_args || return 1
    rclone_command_line rclone_args command_line

    if [[ "${info[DIRECTION]}" == "both" ]]; then
        arrow="↔"
    fi

    log_info "[$pair] $mode ${rclone_args[1]} $arrow ${rclone_args[2]}"
    log_info "[$pair] $command_line"

    status=0
    rclone_run "${rclone_args[@]}" || status=$?

    if (( status == 0 )); then
        log_success "[$pair] $mode done"

        return 0
    fi

    if __interrupted "$status"; then
        log_warn "[$pair] interrupted"

        return "$status"
    fi

    log_error "[$pair] rclone exited with status $status"

    if [[ "$mode" == "bisync" ]] && (( ! sync_options_ref[RESYNC] )); then
        log_info "[$pair] the first bisync run needs --resync (check the paths first)"
    fi

    # rclone's own bisync lock is a plain file; its output is not parsed, so
    # this is said after every failed bisync (D68, Q5).
    if [[ "$mode" == "bisync" ]]; then
        log_info "[$pair] bisync also fails while another bisync of these paths holds rclone's lock (for example a manual 'rclone bisync'), or when an interrupted run left it behind (rclone reports 'prior lock file found'); see rclone's --max-lock"
    fi

    return 1
}

# Runs __sync_pair while holding the pair's lock, so the same pair never
# syncs twice at once (D68). Returns 1 when the pair is locked, cannot be
# locked, or fails, and 130 or 143 when it was interrupted (D85).
__sync_locked() {
    local options_name="$1"
    local extra_name="$2"
    local pair="$3"
    local fd=""
    local holder=""
    local lock
    local status=0

    lock_acquire "sync-$pair" fd holder || status=$?

    if (( status == 1 )); then
        lock="$(lock_path "sync-$pair")"

        if [[ -n "$holder" ]]; then
            log_error "[$pair] already syncing (PID $holder, lock $lock); wait for it, or stop it with 'kill $holder'"
        else
            log_error "[$pair] already syncing (lock $lock); wait for it to finish"
        fi

        return 1
    fi

    if (( status != 0 )); then
        log_error "[$pair] not synced: it cannot be locked"

        return 1
    fi

    __sync_pair "$options_name" "$extra_name" "$pair" || status=$?
    lock_release "$fd"

    return "$status"
}

# shellcheck disable=SC2034 # args is filled and read through namerefs
main() {
    local -A options=()
    local -a args=()
    local -a extra_args=()
    local pair
    local failed=0
    local status

    __parse_args options args extra_args "$@" || return $?

    if (( options[HELP] )); then
        exec bash "$RCLONEX_CMD/help.sh" sync
    fi

    __validate_options options args || return $?

    if ! rclone_available; then
        log_error "rclone not found on PATH (see https://rclone.org/install/)"

        return 1
    fi

    if __needs_confirmation options "${args[@]}"; then
        log_info "About to sync:"
        __print_plan options extra_args "${args[@]}"

        if ! ask_confirm "Proceed?" 0; then
            log_warn "Cancelled; nothing was synced"

            return 1
        fi
    fi

    for pair in "${args[@]}"; do
        status=0
        __sync_locked options extra_args "$pair" || status=$?

        # An interrupt stops every remaining pair and wins over failures.
        if __interrupted "$status"; then
            return "$status"
        fi

        if (( status != 0 )); then
            failed=1
        fi
    done

    if (( failed )); then
        return 1
    fi
}

main "$@"
