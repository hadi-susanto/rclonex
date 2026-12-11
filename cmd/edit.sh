#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=lib/log.sh
source "$RCLONEX_LIB/log.sh"
# shellcheck source=lib/pairs.sh
source "$RCLONEX_LIB/pairs.sh"
# shellcheck source=lib/systemd.sh
source "$RCLONEX_LIB/systemd.sh"
# shellcheck source=lib/prompt.sh
source "$RCLONEX_LIB/prompt.sh"

# Mount settings; they only apply to mount pairs (D13).
readonly __MOUNT_KEYS=(
    MOUNT_VOL_NAME
    MOUNT_CACHE_MODE
    MOUNT_CACHE_DIR
    MOUNT_CACHE_MAX_SIZE
    MOUNT_CACHE_MAX_AGE
)

# Temporary files; removed by the EXIT trap on every path. __edit_tmp is the
# edited copy, __edit_base the template a missing rclonex.conf starts from.
__edit_tmp=""
__edit_base=""

# --set KEY=VALUE and --unset KEY are stored as options[CHANGE:KEY]; an empty
# value unsets the key.
# shellcheck disable=SC2034,SC2153 # namerefs write to the caller's arrays; EDITOR and CHANGES are option keys
__parse_args() {
    local options_name="$1"
    local args_name="$2"
    shift 2

    local -n options_ref="$options_name"
    local -n args_ref="$args_name"
    local key
    local value

    options_ref=(
        [HELP]=0
        [EDITOR]=0
        [GLOBAL]=0
        [CHANGES]=0
    )
    args_ref=()

    while (( $# > 0 )); do
        case "$1" in
            --set | --unset)
                if (( $# < 2 )) || [[ -z "$2" || "$2" == -* ]]; then
                    log_error "Option $1 requires a value"

                    return 2
                fi

                if [[ "$1" == "--set" ]]; then
                    if [[ "$2" != *=* ]]; then
                        log_error "Option --set expects KEY=VALUE: $2"

                        return 2
                    fi

                    key="${2%%=*}"
                    value="${2#*=}"
                else
                    key="$2"
                    value=""
                fi

                if [[ -n "${options_ref[CHANGE:$key]+set}" ]]; then
                    log_error "$key is given more than once"

                    return 2
                fi

                options_ref[CHANGE:$key]="$value"
                options_ref[CHANGES]=$(( options_ref[CHANGES] + 1 ))
                shift 2
                ;;

            -e | --editor)
                options_ref[EDITOR]=1
                shift
                ;;

            --global)
                options_ref[GLOBAL]=1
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

# shellcheck disable=SC2178 # namerefs to the caller's arrays
__validate_options() {
    local options_name="$1"
    local args_name="$2"
    local -n options_ref="$options_name"
    local -n args_ref="$args_name"

    if (( options_ref[GLOBAL] )); then
        if (( ${#args_ref[@]} != 0 )); then
            log_error "--global edits rclonex.conf and takes no pair"

            return 2
        fi
    elif (( ${#args_ref[@]} != 1 )); then
        log_error "Specify exactly one pair, or --global (see 'rclonex edit --help')"

        return 2
    elif ! pair_exists "${args_ref[0]}"; then
        log_error "Unknown pair: ${args_ref[0]}"

        return 2
    fi

    if (( options_ref[EDITOR] && options_ref[CHANGES] )); then
        log_error "-e/--editor cannot be combined with --set/--unset"

        return 2
    fi

    if (( options_ref[CHANGES] )); then
        __validate_changes "$options_name" || return 2

        return 0
    fi

    if (( options_ref[EDITOR] )) && [[ ! -t 0 || ! -t 1 ]]; then
        log_error "edit -e needs a terminal for the editor"

        return 2
    fi

    if [[ ! -t 0 ]]; then
        log_error "edit needs a terminal to ask; use --set KEY=VALUE or --unset KEY without one"

        return 2
    fi
}

# Checks each --set/--unset: an allowed key, not a required key being
# unset, and a valid value.
__validate_changes() {
    local options_name="$1"
    local -n changes_options_ref="$options_name"
    local -a allowed=("${PAIR_KEYS[@]}")
    local option
    local key
    local value

    if (( changes_options_ref[GLOBAL] )); then
        allowed=("${PAIR_GLOBAL_KEYS[@]}")
    fi

    for option in "${!changes_options_ref[@]}"; do
        if [[ "$option" != CHANGE:* ]]; then
            continue
        fi

        key="${option#CHANGE:}"
        value="${changes_options_ref[$option]}"

        if [[ " ${allowed[*]} " != *" $key "* ]]; then
            log_error "Unknown key: $key (allowed: ${allowed[*]})"

            return 1
        fi

        if [[ "$key" == "SYNC_MODE" && "$value" == "none" ]]; then
            continue
        fi

        pair_validate_input "$key" "$value" || return 1
    done
}

# Fills editor_name with the editor command: $VISUAL, then $EDITOR, then nano,
# then vi, using the first one whose program exists.
# shellcheck disable=SC2034 # editor_ref writes to the caller's array
__find_editor() {
    local editor_name="$1"
    local -n editor_ref="$editor_name"
    local candidate
    local -a words=()

    for candidate in "${VISUAL:-}" "${EDITOR:-}" nano vi; do
        if [[ -z "$candidate" ]]; then
            continue
        fi

        # VISUAL/EDITOR may hold arguments (code --wait); this is the one
        # place a user string is split into words, on whitespace only.
        read -r -a words <<< "$candidate"

        if (( ${#words[@]} > 0 )) && command -v -- "${words[0]}" >/dev/null 2>&1; then
            editor_ref=("${words[@]}")

            return 0
        fi
    done

    log_error "No editor found: set VISUAL or EDITOR"

    return 1
}

# Returns 0 when a change turns a pair that has a unit into a sync pair
# (D15): its service would then refuse to mount it on every start.
__adds_sync_mode_with_unit() {
    local pair="$1"
    local old_mode="$2"
    local new_mode="$3"
    local unit

    unit="$(unit_path "$pair")"

    [[ -z "$old_mode" && -n "$new_mode" ]] && [[ -e "$unit" || -L "$unit" ]]
}

__refuse_sync_mode_with_unit() {
    local pair="$1"

    log_error "[$pair] has a service; a sync pair cannot be mounted. Run 'rclonex service disable $pair' before adding SYNC_MODE"
}

# Validates the edited copy. For a pair, old_mode is its SYNC_MODE before the
# edit (for the D15 guard); pair is empty for rclonex.conf.
__copy_valid() {
    local pair="$1"
    local old_mode="$2"
    local -A config=()

    if [[ -z "$pair" ]]; then
        pair_global_valid "$__edit_tmp"

        return $?
    fi

    pair_load_file "$__edit_tmp" "$pair" config || return 1

    if __adds_sync_mode_with_unit "$pair" "$old_mode" "${config[SYNC_MODE]}"; then
        __refuse_sync_mode_with_unit "$pair"

        return 1
    fi
}

# Opens the editor on the copy until it validates or the user gives up.
__edit_in_editor() {
    local base="$1"
    local pair="$2"
    local old_mode="$3"
    local -a editor=()
    local status

    __find_editor editor || return 1

    if ! cp -p -- "$base" "$__edit_tmp"; then
        log_error "Cannot copy $base"

        return 1
    fi

    while true; do
        status=0
        "${editor[@]}" "$__edit_tmp" || status=$?

        if (( status != 0 )); then
            log_error "Editor exited with status $status; nothing was changed"

            return 1
        fi

        if cmp -s -- "$base" "$__edit_tmp"; then
            return 3
        fi

        if __copy_valid "$pair" "$old_mode"; then
            return 0
        fi

        if ! ask_confirm "The file is invalid. Edit again?" 1; then
            log_warn "Changes discarded; nothing was changed"

            return 1
        fi
    done
}

# Fills changes_name from the --set/--unset options and checks them against
# the pair's kind. Returns 2 on a usage error.
# shellcheck disable=SC2034 # set_changes_ref writes to the caller's array
__changes_from_options() {
    local options_name="$1"
    local changes_name="$2"
    local pair="$3"
    local -n set_options_ref="$options_name"
    local -n set_changes_ref="$changes_name"
    local -n set_current_ref="$4"
    local option
    local key
    local new_mode

    set_changes_ref=()

    for option in "${!set_options_ref[@]}"; do
        if [[ "$option" == CHANGE:* ]]; then
            set_changes_ref[${option#CHANGE:}]="${set_options_ref[$option]}"
        fi
    done

    if [[ "${set_changes_ref[SYNC_MODE]:-}" == "none" ]]; then
        set_changes_ref[SYNC_MODE]=""
    fi

    # A value equal to the current one is no change, so the line keeps its
    # quoting.
    for key in "${!set_changes_ref[@]}"; do
        if [[ "${set_changes_ref[$key]}" == "${set_current_ref[$key]:-}" ]]; then
            unset "set_changes_ref[$key]"
        fi
    done

    if [[ -z "$pair" ]]; then
        return 0
    fi

    new_mode="${set_current_ref[SYNC_MODE]:-}"

    if [[ -n "${set_changes_ref[SYNC_MODE]+set}" ]]; then
        new_mode="${set_changes_ref[SYNC_MODE]}"
    fi

    if [[ -z "$new_mode" ]]; then
        return 0
    fi

    for key in "${__MOUNT_KEYS[@]}"; do
        if [[ -n "${set_changes_ref[$key]:-}" ]]; then
            log_error "[$pair] $key only applies to mount pairs; this pair has SYNC_MODE=$new_mode"

            return 2
        fi
    done
}

# Asks for one text key, starting from its current value. Empty unsets it.
__ask_key() {
    local key="$1"
    local fallback="$2"
    local source="$3"
    local -n ask_key_values_ref="$4"
    local value=""

    ask_valid_text "$(pair_key_prompt "$key" "$fallback" "$source")" \
        "${ask_key_values_ref[$key]:-}" value pair_validate_input "$key" || return $?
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

        ask_choice "$(pair_key_prompt SYNC_MODE)" mode none push pull bisync || return $?

        if [[ "$mode" == "none" ]]; then
            mode=""
        fi

        if ! __adds_sync_mode_with_unit "$pair" "$old_mode" "$mode"; then
            break
        fi

        __refuse_sync_mode_with_unit "$pair"
    done

    pair_new_ref[SYNC_MODE]="$mode"
    __ask_key FILTER_FROM "${defaults[FILTER_FROM]}" "${sources[FILTER_FROM]}" "$new_name" || return $?

    # A sync pair drops its mount settings (D13).
    if [[ -n "$mode" ]]; then
        for key in "${__MOUNT_KEYS[@]}"; do
            pair_new_ref["$key"]=""
        done

        return 0
    fi

    for key in "${__MOUNT_KEYS[@]}"; do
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

# Warns about every pair whose running service still uses the old defaults
# (D45).
__warn_active_services() {
    local -a pairs=()
    local -a active=()
    local pair

    pair_list pairs

    for pair in "${pairs[@]}"; do
        if unit_is_active "$pair"; then
            active+=("$pair")
        fi
    done

    if (( ${#active[@]} > 0 )); then
        log_warn "Running services keep the old settings until restarted: ${active[*]} (run 'rclonex service restart <pair>' for each)"
    fi
}

__cleanup() {
    if [[ -n "$__edit_tmp" ]]; then
        rm -f -- "$__edit_tmp"
    fi

    if [[ -n "$__edit_base" ]]; then
        rm -f -- "$__edit_base"
    fi
}

# shellcheck disable=SC2034 # arrays are used through namerefs
main() {
    local -A options=()
    local -a args=()
    local -A current=()
    local -A answers=()
    local -A changes=()
    local pair=""
    local file
    local name
    local base
    local keys_name=PAIR_KEYS
    local key
    local status

    __parse_args options args "$@" || return $?

    if (( options[HELP] )); then
        exec bash "$RCLONEX_CMD/help.sh" edit
    fi

    __validate_options options args || return $?

    if (( options[GLOBAL] )); then
        file="$(pair_global_file)"
        name="rclonex.conf"
        keys_name=PAIR_GLOBAL_KEYS
    else
        pair="${args[0]}"
        file="$(pair_file "$pair")"
        name="pair $pair"
    fi

    if ! mkdir -p -- "${file%/*}"; then
        log_error "Cannot create ${file%/*}"

        return 1
    fi

    if ! __edit_tmp="$(mktemp "${file%/*}/.${file##*/}.edit.XXXXXX")"; then
        log_error "Cannot create a temporary copy next to $file"

        return 1
    fi

    base="$file"

    # A missing rclonex.conf starts from the commented template (D44).
    if [[ ! -e "$file" ]]; then
        if ! __edit_base="$(mktemp "${file%/*}/.${file##*/}.base.XXXXXX")" || ! pair_global_template > "$__edit_base"; then
            log_error "Cannot create a temporary file next to $file"

            return 1
        fi

        base="$__edit_base"
    fi

    pair_read_values "$base" current "$keys_name" 2>/dev/null || current=()

    if (( options[EDITOR] )); then
        status=0
        __edit_in_editor "$base" "$pair" "${current[SYNC_MODE]:-}" || status=$?

        if (( status == 3 )); then
            log_info "No changes"

            return 0
        fi

        (( status == 0 )) || return "$status"
    else
        if ! pair_read_values "$base" current "$keys_name"; then
            log_error "Fix $file first, for example with 'rclonex edit ${pair:---global} -e'"

            return 1
        fi

        if (( options[CHANGES] )); then
            __changes_from_options options changes "$pair" current || return $?
        else
            for key in "${!current[@]}"; do
                answers[$key]="${current[$key]}"
            done

            status=0

            if [[ -n "$pair" ]]; then
                __ask_pair "$pair" answers || status=$?
            else
                __ask_global answers || status=$?
            fi

            if (( status != 0 )); then
                log_warn "Cancelled; nothing was changed"

                return 1
            fi

            if ! __diff_answers current answers changes "$keys_name"; then
                log_info "No changes"

                return 0
            fi

            if ! ask_confirm "Save these changes to $name?" 1; then
                log_warn "Changes discarded; nothing was changed"

                return 1
            fi
        fi

        pair_apply_changes "$base" "$__edit_tmp" changes "$keys_name" || return 1

        if cmp -s -- "$base" "$__edit_tmp"; then
            log_info "No changes"

            return 0
        fi

        if ! __copy_valid "$pair" "${current[SYNC_MODE]:-}"; then
            log_error "Nothing was changed"

            return 1
        fi
    fi

    if ! mv -f -- "$__edit_tmp" "$file"; then
        log_error "Cannot save $file"

        return 1
    fi

    __edit_tmp=""
    log_success "Saved $name"

    if [[ -z "$pair" ]]; then
        __warn_active_services
    elif unit_is_active "$pair"; then
        log_warn "[$pair] its service is running; run 'rclonex service restart $pair' to apply the change"
    fi
}

trap '__cleanup' EXIT

main "$@"
