#!/usr/bin/env bash
#
# Part of cmd/edit.sh: the interactive edit (D42), which asks for every key
# starting from its current value. Sourced only by cmd/edit.sh, which provides
# the libraries, __valid_input, and the guard helpers
# (__adds_sync_mode_with_unit, __refuse_sync_mode_with_unit,
# __breaks_schedule).

# Asks for one text key, starting from its current value. Empty unsets it.
__ask_key() {
    local key="$1"
    local fallback="$2"
    local source="$3"
    local -n ask_key_values_ref="$4"
    local value=""

    ask_valid_text "$(pair_key_prompt "$key" "$fallback" "$source")" \
        "${ask_key_values_ref[$key]:-}" value __valid_input "$key" || return $?
    ask_key_values_ref["$key"]="$value"
}

# Asks for the cache mode; "default" unsets it.
__ask_cache_mode() {
    local fallback="$1"
    local source="$2"
    local -n ask_mode_values_ref="$3"
    local value="${ask_mode_values_ref[MOUNT_CACHE_MODE]:-}"

    if [[ -z "$value" ]]; then
        value="default"
    fi

    ask_choice "$(pair_key_prompt MOUNT_CACHE_MODE "$fallback" "$source")" value \
        default off minimal writes full || return $?

    if [[ "$value" == "default" ]]; then
        value=""
    fi

    ask_mode_values_ref[MOUNT_CACHE_MODE]="$value"
}

# Asks for every key of a pair, starting from the file's own values, and
# fills new_name with the answers (D42).
__ask_pair() {
    local pair="$1"
    local new_name="$2"
    local -n pair_new_ref="$new_name"
    local -A defaults=()
    local -A sources=()
    local old_mode="${pair_new_ref[SYNC_MODE]:-}"
    local mode
    local key

    if ! pair_defaults defaults sources; then
        log_warn "rclonex.conf is invalid; showing built-in defaults"
    fi

    __ask_key REMOTE "" "" "$new_name" || return $?
    __ask_key LOCAL "" "" "$new_name" || return $?

    while true; do
        mode="${pair_new_ref[SYNC_MODE]:-}"

        if [[ -z "$mode" ]]; then
            mode="none"
        fi

        ask_choice "$(pair_key_prompt SYNC_MODE)" mode none "${PAIR_SYNC_MODES[@]}" || return $?

        if [[ "$mode" == "none" ]]; then
            mode=""
        fi

        if __adds_sync_mode_with_unit "$pair" "$old_mode" "$mode"; then
            __refuse_sync_mode_with_unit "$pair"

            continue
        fi

        # Only the missing SYNC_MODE is checked here; SCHEDULE is asked later.
        if [[ -z "$mode" ]] && __breaks_schedule "$pair" "" "-"; then
            continue
        fi

        break
    done

    pair_new_ref[SYNC_MODE]="$mode"
    __ask_key FILTER_FROM "${defaults[FILTER_FROM]}" "${sources[FILTER_FROM]}" "$new_name" || return $?

    # A sync pair drops its mount settings (D13) and asks for its schedule
    # settings; a mount pair drops the schedule settings (D80).
    if [[ -n "$mode" ]]; then
        for key in "${PAIR_MOUNT_KEYS[@]}"; do
            pair_new_ref["$key"]=""
        done

        for key in "${PAIR_SCHEDULE_KEYS[@]}"; do
            __ask_key "$key" "${defaults[$key]}" "${sources[$key]}" "$new_name" || return $?
        done

        return 0
    fi

    for key in "${PAIR_SCHEDULE_KEYS[@]}"; do
        pair_new_ref["$key"]=""
    done

    for key in "${PAIR_MOUNT_KEYS[@]}"; do
        if [[ "$key" == "MOUNT_CACHE_MODE" ]]; then
            __ask_cache_mode "${defaults[$key]}" "${sources[$key]}" "$new_name" || return $?
        else
            __ask_key "$key" "${defaults[$key]}" "${sources[$key]}" "$new_name" || return $?
        fi
    done
}

# Asks for every key of rclonex.conf; the fallback is the built-in default.
__ask_global() {
    local new_name="$1"
    local -A builtin=()
    local key

    pair_builtin_defaults builtin

    for key in "${PAIR_GLOBAL_KEYS[@]}"; do
        if [[ "$key" == "MOUNT_CACHE_MODE" ]]; then
            __ask_cache_mode "${builtin[$key]}" built-in "$new_name" || return $?
        else
            __ask_key "$key" "${builtin[$key]}" built-in "$new_name" || return $?
        fi
    done
}

# Fills changes_name with the keys whose answer differs from the current
# value and prints them as "KEY: old -> new" on stderr. Returns 1 when
# nothing changed.
# shellcheck disable=SC2034 # diff_changes_ref writes to the caller's array
__diff_answers() {
    local -n diff_current_ref="$1"
    local -n diff_new_ref="$2"
    local -n diff_changes_ref="$3"
    local -n diff_keys_ref="$4"
    local key
    local old
    local new

    diff_changes_ref=()

    for key in "${diff_keys_ref[@]}"; do
        old="${diff_current_ref[$key]:-}"
        new="${diff_new_ref[$key]:-}"

        if [[ "$old" == "$new" ]]; then
            continue
        fi

        diff_changes_ref["$key"]="$new"
        printf '  %s: %s -> %s\n' "$key" "${old:-(unset)}" "${new:-(unset)}" >&2
    done

    (( ${#diff_changes_ref[@]} > 0 ))
}