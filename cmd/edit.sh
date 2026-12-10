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

# Temporary copy being edited; removed by the EXIT trap on every path.
__edit_tmp=""

# shellcheck disable=SC2034 # namerefs write to the caller's arrays
__parse_args() {
    local options_name="$1"
    local args_name="$2"
    shift 2

    local -n options_ref="$options_name"
    local -n args_ref="$args_name"

    options_ref=(
        [HELP]=0
    )
    args_ref=()

    while (( $# > 0 )); do
        case "$1" in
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

    if (( ${#args_ref[@]} != 1 )); then
        log_error "Specify exactly one pair (see 'rclonex edit --help')"

        return 2
    fi

    if ! pair_exists "${args_ref[0]}"; then
        log_error "Unknown pair: ${args_ref[0]}"

        return 2
    fi

    if [[ ! -t 0 || ! -t 1 ]]; then
        log_error "edit needs a terminal for the editor"

        return 2
    fi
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

# Returns 0 when the edited copy turns a pair that has a unit into a sync
# pair (D15): its service would then refuse to mount it on every start.
__adds_sync_mode_with_unit() {
    local pair="$1"
    local old_mode="$2"
    local new_mode="$3"
    local unit

    unit="$(unit_path "$pair")"

    [[ -z "$old_mode" && -n "$new_mode" ]] && [[ -e "$unit" || -L "$unit" ]]
}

__cleanup() {
    if [[ -n "$__edit_tmp" ]]; then
        rm -f -- "$__edit_tmp"
    fi
}

# shellcheck disable=SC2034 # args and config are used through namerefs
main() {
    local -A options=()
    local -a args=()
    local -a editor=()
    local -A config=()
    local -A old_config=()
    local old_mode=""
    local pair
    local file
    local status

    __parse_args options args "$@" || return $?

    if (( options[HELP] )); then
        exec bash "$RCLONEX_CMD/help.sh" edit
    fi

    __validate_options options args || return $?

    pair="${args[0]}"
    file="$(pair_file "$pair")"
    __find_editor editor || return 1

    if ! __edit_tmp="$(mktemp "${file%/*}/.$pair.conf.edit.XXXXXX")"; then
        log_error "Cannot create a temporary copy next to $file"

        return 1
    fi

    if ! cp -p -- "$file" "$__edit_tmp"; then
        log_error "Cannot copy $file"

        return 1
    fi

    if pair_load "$pair" old_config 2>/dev/null; then
        old_mode="${old_config[SYNC_MODE]}"
    fi

    while true; do
        status=0
        "${editor[@]}" "$__edit_tmp" || status=$?

        if (( status != 0 )); then
            log_error "Editor exited with status $status; $file is unchanged"

            return 1
        fi

        if cmp -s -- "$file" "$__edit_tmp"; then
            log_info "No changes"

            return 0
        fi

        if pair_load_file "$__edit_tmp" "$pair" config; then
            if ! __adds_sync_mode_with_unit "$pair" "$old_mode" "${config[SYNC_MODE]}"; then
                break
            fi

            log_error "[$pair] has a service; a sync pair cannot be mounted. Run 'rclonex service disable $pair' before adding SYNC_MODE"
        fi

        if ! ask_confirm "The pair is invalid. Edit again?" 1; then
            log_warn "Changes discarded; $file is unchanged"

            return 1
        fi
    done

    if ! mv -f -- "$__edit_tmp" "$file"; then
        log_error "Cannot save $file"

        return 1
    fi

    __edit_tmp=""
    log_success "Saved pair $pair"

    if unit_is_active "$pair"; then
        log_warn "[$pair] its service is running; run 'rclonex service restart $pair' to apply the change"
    fi
}

trap '__cleanup' EXIT

main "$@"
