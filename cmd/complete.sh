#!/usr/bin/env bash
set -euo pipefail

# Hidden command behind Tab completion (D92): `rclonex __complete <words>...`
# gets the words after `rclonex` up to and including the word being
# completed, and prints the candidates for that last word, one per line
# (D93). A first line `@files` or `@dirs` asks the shell for its own path
# completion instead. The shims in completion/ call it.
#
# Unlike other commands it has no help and no __validate_options: every
# argument is a word to complete, `-h` included. It always exits 0 and never
# writes to stderr, and it reads only files (D94): pairs.d, rclonex.conf,
# and the unit directory. The one exception is `rclone listremotes` for
# `add --remote`.

# shellcheck source=lib/log.sh
source "$RCLONEX_LIB/log.sh"
# shellcheck source=lib/pairs.sh
source "$RCLONEX_LIB/pairs.sh"
# shellcheck source=lib/systemd.sh
source "$RCLONEX_LIB/systemd.sh"
# shellcheck source=lib/schedule.sh
source "$RCLONEX_LIB/schedule.sh"

# Commands offered at the command position, `help` included; `__complete`
# itself is never offered.
readonly -a __COMPLETE_COMMANDS=(add check edit help list log mount remove schedule service sync unmount)

# Actions of service and schedule; the unit-only `ready` and `notify` are
# left out (D96).
readonly -a __COMPLETE_ACTIONS=(enable disable restart status)

readonly -a __COMPLETE_CACHE_MODES=(off minimal writes full)

# Long options per command, or per command/action for service and schedule
# (D96). Every context also gets --help.
declare -grA __COMPLETE_OPTIONS=(
    [add]="--remote --local --sync-mode --filter-from --vol-name --cache-mode --cache-dir --cache-max-size --cache-max-age --schedule --on-ac-power --random-delay"
    [check]="--offline"
    [edit]="--set --unset --global"
    [list]="--porcelain"
    [log]="--lines --follow --since --last"
    [mount]="--foreground"
    [remove]="--yes"
    [sync]="--dry-run --resync --yes"
    [unmount]=""
    [service]=""
    [service/enable]=""
    [service/disable]=""
    [service/restart]=""
    [service/status]="--porcelain"
    [schedule]=""
    [schedule/enable]="--schedule --on-ac-power --random-delay --yes"
    [schedule/disable]=""
    [schedule/restart]=""
    [schedule/status]="--porcelain"
)

# Short forms, keyed by "<command>:<short>" because -f differs between add
# and log. A short form counts as its long form when hiding given options.
declare -grA __COMPLETE_SHORT=(
    [add:-r]="--remote"
    [add:-l]="--local"
    [add:-s]="--sync-mode"
    [add:-f]="--filter-from"
    [edit:-g]="--global"
    [log:-n]="--lines"
    [log:-f]="--follow"
    [remove:-y]="--yes"
    [sync:-y]="--yes"
    [schedule:-y]="--yes"
)

# Long options that take the next word as their value.
readonly __COMPLETE_VALUE_OPTIONS=" --remote --local --sync-mode --filter-from --vol-name --cache-mode --cache-dir --cache-max-size --cache-max-age --schedule --random-delay --set --unset --lines --since "

# Options that may be given more than once, so they stay on offer.
readonly __COMPLETE_REPEATABLE=" --set --unset "

# Commands whose words after `--` are file names for rclone or journalctl
# (D98).
readonly __COMPLETE_PASSTHROUGH=" sync mount log "

# Splits the words into the context of the last one. options[CUR] is the
# word being completed; options[CMD] and options[ACTION] the command and
# service/schedule action; options[GIVEN] the long options seen, space
# separated; options[EXPECT] the option whose value CUR is (empty when
# none); options[SEPARATOR] 1 after `--`. args receives the positionals
# before `--`.
# shellcheck disable=SC2034,SC2178,SC2153 # namerefs write to the caller's arrays; ACTION is an option key
__parse_args() {
    local options_name="$1"
    local args_name="$2"
    shift 2

    local -n options_ref="$options_name"
    local -n args_ref="$args_name"
    local -a words=("$@")
    local count="$#"
    local index
    local word
    local long

    options_ref=(
        [CUR]=""
        [CMD]=""
        [ACTION]=""
        [GIVEN]=" "
        [EXPECT]=""
        [SEPARATOR]=0
        [POSITION]=0
    )
    args_ref=()

    if (( count > 0 )); then
        options_ref[CUR]="${words[count - 1]}"
    fi

    if (( count <= 1 )); then
        return 0
    fi

    options_ref[CMD]="${words[0]}"
    options_ref[POSITION]=1

    for (( index = 1; index < count - 1; index++ )); do
        word="${words[index]}"

        if (( options_ref[SEPARATOR] )); then
            continue
        fi

        if [[ -n "${options_ref[EXPECT]}" ]]; then
            options_ref[EXPECT]=""
            continue
        fi

        if [[ "$word" == "--" ]]; then
            options_ref[SEPARATOR]=1
            continue
        fi

        if [[ "$word" == -* ]]; then
            long="$(__long_option "${options_ref[CMD]}" "${word%%=*}")"
            options_ref[GIVEN]+="$long "

            if [[ "$word" != *=* && "$__COMPLETE_VALUE_OPTIONS" == *" $long "* ]]; then
                options_ref[EXPECT]="$long"
            fi

            continue
        fi

        if [[ "${options_ref[CMD]}" == "service" || "${options_ref[CMD]}" == "schedule" ]] \
            && [[ -z "${options_ref[ACTION]}" ]]; then
            options_ref[ACTION]="$word"
            continue
        fi

        args_ref+=("$word")
    done
}

# Prints the long form of an option word: its short form's long form for
# the command, --help for -h, or the word itself.
__long_option() {
    local cmd="$1"
    local word="$2"

    if [[ "$word" == "-h" ]]; then
        printf '%s\n' "--help"

        return 0
    fi

    printf '%s\n' "${__COMPLETE_SHORT[$cmd:$word]:-$word}"
}

# Prints each candidate that starts with prefix, one per line.
__print_matching() {
    local prefix="$1"
    shift
    local candidate

    for candidate in "$@"; do
        if [[ "$candidate" == "$prefix"* ]]; then
            printf '%s\n' "$candidate"
        fi
    done
}

# Fills result_name with the pair IDs of one kind: all, sync (SYNC_MODE
# set), or mount (no SYNC_MODE). A file that does not parse is left out of
# sync and mount.
# shellcheck disable=SC2034 # kind_pairs_ref writes to the caller's array
__pairs_of_kind() {
    local kind="$1"
    local result_name="$2"
    local -n kind_pairs_ref="$result_name"
    local -a all_pairs=()
    local pair
    local file
    local is_sync
    local want_sync=0

    if [[ "$kind" == "sync" ]]; then
        want_sync=1
    fi

    pair_list all_pairs
    kind_pairs_ref=()

    if [[ "$kind" == "all" ]]; then
        kind_pairs_ref=("${all_pairs[@]}")

        return 0
    fi

    for pair in "${all_pairs[@]}"; do
        local -A kind_values=()
        local -a kind_args=()

        file="$(pair_file "$pair")" || continue
        pair_read_values "$file" kind_values PAIR_KEYS kind_args || continue

        is_sync=0

        if [[ -n "${kind_values[SYNC_MODE]:-}" ]]; then
            is_sync=1
        fi

        if (( is_sync == want_sync )); then
            kind_pairs_ref+=("$pair")
        fi
    done
}

# Fills result_name with the pair IDs that own a unit of a kind: mount (a
# mount service), schedule (a timer), or empty for any rclonex-*.service;
# orphans included (D95).
# shellcheck disable=SC2034 # owners_ref writes to the caller's array
__unit_owners() {
    local kind="$1"
    local result_name="$2"
    local -n owners_ref="$result_name"
    local -a owner_files=()
    local owner_file
    local pair

    owners_ref=()
    unit_list_files owner_files "$kind"

    for owner_file in "${owner_files[@]}"; do
        pair="$(unit_pair_name "$owner_file")"

        if pair_valid_id "$pair"; then
            owners_ref+=("$pair")
        fi
    done
}

# Prints the pair candidates of the positional slot (D95).
__complete_pairs() {
    local options_name="$1"
    local args_name="$2"
    local -n pair_options_ref="$options_name"
    local -n pair_args_ref="$args_name"
    local cmd="${pair_options_ref[CMD]}"
    local action="${pair_options_ref[ACTION]}"
    local cur="${pair_options_ref[CUR]}"
    local -a candidates=()
    local -a owners=()
    local -a remaining=()
    local pair

    if [[ "$cmd" == "sync" ]]; then
        __pairs_of_kind sync candidates

        for pair in "${candidates[@]}"; do
            if [[ " ${pair_args_ref[*]} " != *" $pair "* ]]; then
                remaining+=("$pair")
            fi
        done

        __print_matching "$cur" "${remaining[@]}"

        return 0
    fi

    if (( ${#pair_args_ref[@]} > 0 )); then
        return 0
    fi

    case "$cmd/$action" in
        edit/)
            if [[ "${pair_options_ref[GIVEN]}" != *" --global "* ]]; then
                __pairs_of_kind all candidates
            fi
            ;;

        remove/ | check/)
            __pairs_of_kind all candidates
            ;;

        mount/ | unmount/ | service/enable)
            __pairs_of_kind mount candidates
            ;;

        schedule/enable)
            __pairs_of_kind sync candidates
            ;;

        service/disable | service/restart | service/status)
            __unit_owners mount candidates
            ;;

        schedule/disable | schedule/restart | schedule/status)
            __unit_owners schedule candidates
            ;;

        log/)
            __pairs_of_kind all candidates
            __unit_owners "" owners
            candidates+=("${owners[@]}")
            __unit_owners schedule owners
            candidates+=("${owners[@]}")

            if (( ${#candidates[@]} > 0 )); then
                mapfile -t candidates < <(printf '%s\n' "${candidates[@]}" | sort -u)
            fi
            ;;
    esac

    __print_matching "$cur" "${candidates[@]}"
}

# Prints the keys `edit --set` or `--unset` can name: rclonex.conf's keys
# with --global, else a pair's. For --unset, only the keys set in the file
# when it parses.
__complete_edit_keys() {
    local option="$1"
    local global="$2"
    local pair="$3"
    local cur="$4"
    local -a keys=()
    local -A key_values=()
    local file
    local key

    if (( global )); then
        keys=("${PAIR_GLOBAL_KEYS[@]}")
    else
        keys=("${PAIR_KEYS[@]}")
    fi

    if [[ "$option" == "--set" ]]; then
        __print_matching "$cur" "${keys[@]/%/=}"

        return 0
    fi

    if (( global )); then
        file="$(pair_global_file)"

        if [[ -f "$file" ]] && pair_read_values "$file" key_values PAIR_GLOBAL_KEYS; then
            keys=()

            for key in "${PAIR_GLOBAL_KEYS[@]}"; do
                if [[ -n "${key_values[$key]+set}" ]]; then
                    keys+=("$key")
                fi
            done
        fi
    elif [[ -n "$pair" ]] && pair_exists "$pair"; then
        pair_file_keys "$pair" keys || keys=("${PAIR_KEYS[@]}")
    fi

    __print_matching "$cur" "${keys[@]}"
}

# Prints the values `edit --set KEY=` can take for an enum key, as
# KEY=VALUE; other keys get none (D97).
__complete_edit_value() {
    local cur="$1"
    local key="${cur%%=*}"
    local -a values=()

    case "$key" in
        SYNC_MODE)
            values=("${PAIR_SYNC_MODES[@]}")
            ;;

        MOUNT_CACHE_MODE)
            values=("${__COMPLETE_CACHE_MODES[@]}")
            ;;

        SCHEDULE_AC_POWER)
            values=(true false)
            ;;

        SCHEDULE)
            schedule_shorthands values
            ;;
    esac

    if (( ${#values[@]} > 0 )); then
        __print_matching "$cur" "${values[@]/#/$key=}"
    fi
}

# Prints the candidates for the value of an option (D97).
__complete_value() {
    local options_name="$1"
    local args_name="$2"
    local -n value_options_ref="$options_name"
    local -n value_args_ref="$args_name"
    local option="${value_options_ref[EXPECT]}"
    local cur="${value_options_ref[CUR]}"
    local global=0
    local -a values=()

    if [[ "${value_options_ref[GIVEN]}" == *" --global "* ]]; then
        global=1
    fi

    case "$option" in
        --remote)
            if command -v rclone > /dev/null 2>&1; then
                mapfile -t values < <(rclone listremotes 2>/dev/null || true)
            fi
            ;;

        --local | --cache-dir)
            printf '@dirs\n'

            return 0
            ;;

        --filter-from)
            printf '@files\n'

            return 0
            ;;

        --sync-mode)
            values=("${PAIR_SYNC_MODES[@]}" none)
            ;;

        --cache-mode)
            values=("${__COMPLETE_CACHE_MODES[@]}")
            ;;

        --schedule)
            schedule_shorthands values
            ;;

        --set)
            if [[ "$cur" == *=* ]]; then
                __complete_edit_value "$cur"
            else
                __complete_edit_keys --set "$global" "${value_args_ref[0]:-}" "$cur"
            fi

            return 0
            ;;

        --unset)
            __complete_edit_keys --unset "$global" "${value_args_ref[0]:-}" "$cur"

            return 0
            ;;

        --lines)
            values=(all)
            ;;

        --since)
            values=(today yesterday)
            ;;
    esac

    __print_matching "$cur" "${values[@]}"
}

# Prints the options of the context that are not given yet, plus --help
# (D96). Before a service/schedule action, only --help.
__complete_options() {
    local options_name="$1"
    local -n opt_options_ref="$options_name"
    local cmd="${opt_options_ref[CMD]}"
    local context="$cmd"
    local option
    local -a candidates=()

    if [[ "$cmd" == "service" || "$cmd" == "schedule" ]] && [[ -n "${opt_options_ref[ACTION]}" ]]; then
        context="$cmd/${opt_options_ref[ACTION]}"
    fi

    for option in ${__COMPLETE_OPTIONS[$context]:-} --help; do
        if [[ "${opt_options_ref[GIVEN]}" != *" $option "* || "$__COMPLETE_REPEATABLE" == *" $option "* ]]; then
            candidates+=("$option")
        fi
    done

    __print_matching "${opt_options_ref[CUR]}" "${candidates[@]}"
}

__complete() {
    local -A options=()
    local -a args=()
    local cmd

    __parse_args options args "$@"
    cmd="${options[CMD]}"

    if (( ! options[POSITION] )); then
        if [[ "${options[CUR]}" == -* ]]; then
            __print_matching "${options[CUR]}" --help
        else
            __print_matching "${options[CUR]}" "${__COMPLETE_COMMANDS[@]}"
        fi

        return 0
    fi

    if [[ "$cmd" == "help" ]]; then
        if (( ${#args[@]} == 0 )) && [[ "${options[CUR]}" != -* ]]; then
            __print_matching "${options[CUR]}" "${__COMPLETE_COMMANDS[@]}"
        fi

        return 0
    fi

    if [[ -z "${__COMPLETE_OPTIONS[$cmd]+set}" ]]; then
        return 0
    fi

    if (( options[SEPARATOR] )); then
        if [[ "$__COMPLETE_PASSTHROUGH" == *" $cmd "* ]]; then
            printf '@files\n'
        fi

        return 0
    fi

    if [[ -n "${options[EXPECT]}" ]]; then
        __complete_value options args

        return 0
    fi

    if [[ "${options[CUR]}" == -* ]]; then
        __complete_options options

        return 0
    fi

    if [[ ("$cmd" == "service" || "$cmd" == "schedule") && -z "${options[ACTION]}" ]]; then
        __print_matching "${options[CUR]}" "${__COMPLETE_ACTIONS[@]}"

        return 0
    fi

    if [[ ("$cmd" == "service" || "$cmd" == "schedule") && -z "${__COMPLETE_OPTIONS[$cmd/${options[ACTION]}]+set}" ]]; then
        return 0
    fi

    __complete_pairs options args
}

main() {
    exec 2>/dev/null

    __complete "$@" || true

    return 0
}

main "$@"
