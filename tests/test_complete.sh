#!/usr/bin/env bash
set -euo pipefail

# Tab completion: the hidden `rclonex __complete` command (cmd/complete.sh)
# and the shims in completion/ (spec 14, D92-D101).

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

readonly __BASH_COMPLETION=/usr/share/bash-completion/bash_completion

# Two sync pairs, two mount pairs, a broken file, a mount unit, a schedule
# (service and timer), an orphan timer, and two remotes.
__fixtures() {
    local pairs="$RCLONEX_CONFIG_DIR/pairs.d"

    mkdir -p "$pairs" "$RCLONEX_UNIT_DIR"
    printf 'REMOTE=od:docs\nLOCAL=/srv/docs\nSYNC_MODE=bisync\n' > "$pairs/docs.conf"
    printf 'REMOTE=od:notes\nLOCAL=/srv/notes\nSYNC_MODE=push\nMOUNT_CACHE_MODE=full\n' > "$pairs/notes.conf"
    printf 'REMOTE=od:photos\nLOCAL=/srv/photos\n' > "$pairs/photos.conf"
    printf 'REMOTE=od:films\nLOCAL=/srv/films\nRCLONE_ARG=--verbose\n' > "$pairs/films.conf"
    printf 'not a key line\n' > "$pairs/broken.conf"

    printf '# Managed by rclonex\n# Kind: mount\n' > "$RCLONEX_UNIT_DIR/rclonex-photos.service"
    printf '# Managed by rclonex\n# Kind: schedule\n' > "$RCLONEX_UNIT_DIR/rclonex-docs.service"
    printf '# Managed by rclonex\n# Kind: schedule\n' > "$RCLONEX_UNIT_DIR/rclonex-docs.timer"
    printf '# Managed by rclonex\n# Kind: schedule\n' > "$RCLONEX_UNIT_DIR/rclonex-gone.timer"
    printf '# Managed by rclonex\n# Kind: notify\n' > "$RCLONEX_UNIT_DIR/rclonex-notify@.service"

    mock_reply rclone.listremotes 0 $'od:\npcloud:'
}

# Runs `rclonex __complete <words>...` and checks the candidates, joined by
# spaces, and that nothing went to stderr.
__expect() {
    local expected="$1"
    shift

    rclonex_run __complete "$@"

    assert_status 0
    assert_eq "$expected" "$(printf '%s\n' "$RUN_STDOUT" | paste -sd ' ')" "__complete $*"
    assert_eq "" "$RUN_STDERR" "stderr of __complete $*"
}

# Prints the long options listed in a help text, --help excluded, sorted.
__help_options() {
    local line

    while IFS= read -r line; do
        if [[ "$line" =~ ^\ +(-[a-zA-Z],\ )?(--[a-z][a-z-]*)(\ |$) && "${BASH_REMATCH[2]}" != "--help" ]]; then
            printf '%s\n' "${BASH_REMATCH[2]}"
        fi
    done <<< "$1" | sort -u | paste -sd ' '
}

# Prints the long options __complete offers for the given words, --help
# excluded, sorted.
__offered_options() {
    "$RCLONEX_REPO_DIR/rclonex" __complete "$@" | grep -vx -- '--help' | sort -u | paste -sd ' '
}

test_commands_at_the_command_position() {
    __expect "add check edit help list log mount remove schedule service sync unmount" ''
    __expect "sync" sy
    __expect "--help" -
    __expect "add check edit help list log mount remove schedule service sync unmount" help ''
    __expect "" help sync ''
    __expect "" bogus ''
}

test_pairs_depend_on_the_command() {
    __fixtures

    __expect "docs notes" sync ''
    __expect "notes" sync docs ''
    __expect "" sync docs notes ''
    __expect "films photos" mount ''
    __expect "films photos" unmount ''
    __expect "films photos" service enable ''
    __expect "photos" service disable ''
    __expect "photos" service status ''
    __expect "docs notes" schedule enable ''
    __expect "docs gone" schedule restart ''
    __expect "broken docs films gone notes photos" log ''
    __expect "broken docs films notes photos" edit ''
    __expect "broken docs films notes photos" remove ''
    __expect "broken docs films notes photos" check ''
    __expect "photos" check p
    __expect "" add ''
    __expect "" list ''
    __expect "" edit docs ''
    __expect "" edit --global ''
    __expect "" mount photos ''
}

test_actions_of_service_and_schedule() {
    __fixtures

    __expect "enable disable restart status" service ''
    __expect "enable disable restart status" schedule ''
    __expect "status" schedule st
    __expect "--help" service -
    __expect "--porcelain --help" service status -
    __expect "--help" service --porcelain status -
    __expect "--schedule --on-ac-power --random-delay --yes --help" schedule enable docs -
    __expect "--help" service enable -
}

test_options_are_offered_once() {
    __expect "--dry-run --resync --yes --help" sync --
    __expect "--dry-run --resync --help" sync -y --
    __expect "--dry-run --resync --help" sync docs --yes -
    __expect "--porcelain --help" list -
    __expect "--set --unset --global --help" edit --set A=1 --
    __expect "--set --unset --help" edit docs -g -
    __expect "--lines --since --last --help" log docs -f -
    __expect "--remote --local --sync-mode --vol-name --cache-mode --cache-dir --cache-max-size --cache-max-age --schedule --on-ac-power --random-delay --help" add x -f a --
}

test_option_values() {
    __fixtures

    __expect "push pull bisync copy-push copy-pull move-push move-pull none" add x --sync-mode ''
    __expect "copy-push copy-pull" add x -s copy
    __expect "off minimal writes full" add x --cache-mode ''
    __expect "@dirs" add x -l ''
    __expect "@dirs" add x --cache-dir ''
    __expect "@files" add x --filter-from ''
    __expect "@files" add x -f ''
    __expect "1m 2m 3m 4m 5m 6m 10m 12m 15m 20m 30m 1h 2h 3h 4h 6h 8h 12h 1d" add x --schedule ''
    __expect "1m 10m 12m 15m 1h 12h 1d" schedule enable docs --schedule 1
    __expect "" add x --vol-name ''
    __expect "" add x --random-delay ''
    __expect "all" log docs -n ''
    __expect "today yesterday" log docs --since ''
}

test_remote_value_runs_listremotes_only_there() {
    __fixtures

    __expect "od: pcloud:" add x --remote ''
    assert_mock_log "rclone listremotes"

    : > "$MOCK_LOG"
    __expect "pcloud:" add x -r p
    mock_missing rclone
    __expect "" add x -r ''
}

test_edit_keys_and_values() {
    __fixtures

    __expect "REMOTE= LOCAL= SYNC_MODE= FILTER_FROM= SCHEDULE= SCHEDULE_AC_POWER= SCHEDULE_RANDOM_DELAY= MOUNT_VOL_NAME= MOUNT_CACHE_MODE= MOUNT_CACHE_DIR= MOUNT_CACHE_MAX_SIZE= MOUNT_CACHE_MAX_AGE=" edit docs --set ''
    __expect "FILTER_FROM= SCHEDULE_AC_POWER= SCHEDULE_RANDOM_DELAY= MOUNT_CACHE_MODE= MOUNT_CACHE_DIR= MOUNT_CACHE_MAX_SIZE= MOUNT_CACHE_MAX_AGE=" edit --global --set ''
    __expect "SCHEDULE= SCHEDULE_AC_POWER= SCHEDULE_RANDOM_DELAY=" edit docs --set SCH
    __expect "SYNC_MODE=push SYNC_MODE=pull SYNC_MODE=bisync SYNC_MODE=copy-push SYNC_MODE=copy-pull SYNC_MODE=move-push SYNC_MODE=move-pull" edit docs --set SYNC_MODE=
    __expect "SYNC_MODE=bisync" edit docs --set SYNC_MODE=bi
    __expect "MOUNT_CACHE_MODE=writes" edit photos --set MOUNT_CACHE_MODE=w
    __expect "SCHEDULE_AC_POWER=true SCHEDULE_AC_POWER=false" edit docs --set SCHEDULE_AC_POWER=
    __expect "SCHEDULE=1d" edit docs --set SCHEDULE=1d
    __expect "" edit docs --set LOCAL=
    __expect "REMOTE LOCAL SYNC_MODE MOUNT_CACHE_MODE" edit notes --unset ''
    __expect "REMOTE LOCAL" edit films --unset ''
    __expect "REMOTE LOCAL SYNC_MODE FILTER_FROM SCHEDULE SCHEDULE_AC_POWER SCHEDULE_RANDOM_DELAY MOUNT_VOL_NAME MOUNT_CACHE_MODE MOUNT_CACHE_DIR MOUNT_CACHE_MAX_SIZE MOUNT_CACHE_MAX_AGE" edit broken --unset ''

    printf 'MOUNT_CACHE_MAX_SIZE=5G\n' > "$RCLONEX_CONFIG_DIR/rclonex.conf"
    __expect "MOUNT_CACHE_MAX_SIZE" edit -g --unset ''
}

test_after_double_dash() {
    __fixtures

    __expect "@files" sync docs -- ''
    __expect "@files" mount photos -- --vfs ''
    __expect "@files" log docs -- ''
    __expect "" remove docs -- ''
    __expect "" check -- ''
}

test_reads_only_files() {
    __fixtures

    __expect "photos" service disable ''
    __expect "docs gone" schedule status ''
    __expect "films photos" unmount ''
    __expect "1m 2m 3m 4m 5m 6m 10m 12m 15m 20m 30m 1h 2h 3h 4h 6h 8h 12h 1d" edit docs --set SCHEDULE= --schedule ''

    assert_no_mock_calls
}

test_help_options_match_completion() {
    local cmd
    local action
    local union

    for cmd in list add remove edit sync mount unmount check log; do
        rclonex_run "$cmd" --help
        assert_eq "$(__help_options "$RUN_STDOUT")" "$(__offered_options "$cmd" x --)" "options of $cmd"
    done

    for cmd in service schedule; do
        rclonex_run "$cmd" --help
        union="$(for action in enable disable restart status; do
            "$RCLONEX_REPO_DIR/rclonex" __complete "$cmd" "$action" x --
        done | grep -vx -- '--help' | sort -u | paste -sd ' ')"
        assert_eq "$(__help_options "$RUN_STDOUT")" "$union" "options of $cmd"
    done
}

# Runs _rclonex from completion/rclonex.bash in a fresh bash, with
# bash-completion loaded first when the first argument is "bc", for the
# given COMP_WORDS, and prints COMPREPLY one per line. COMP_LINE is the
# words joined by spaces, or SHIM_LINE when set (what was typed).
__bash_shim() {
    ln -sf -- "$RCLONEX_REPO_DIR/rclonex" "$SANDBOX/bin/rclonex"

    cat > "$SANDBOX/shim.bash" <<'SCRIPT'
set -u
mode="$1"
shift

if [[ "$mode" == "bc" ]]; then
    source "$SHIM_BASH_COMPLETION"
fi

source "$SHIM_REPO/completion/rclonex.bash"
COMP_WORDS=("$@")
COMP_CWORD=$(( $# - 1 ))
COMP_LINE="${SHIM_LINE:-$*}"
COMP_POINT=${#COMP_LINE}
_rclonex
printf '%s\n' "${COMPREPLY[@]}"
SCRIPT

    SHIM_REPO="$RCLONEX_REPO_DIR" SHIM_BASH_COMPLETION="$__BASH_COMPLETION" \
        run_cmd bash "$SANDBOX/shim.bash" "$@"
}

test_bash_shim_without_bash_completion() {
    __fixtures

    __bash_shim plain rclonex sy
    assert_status 0
    assert_eq "sync" "$RUN_STDOUT"

    __bash_shim plain rclonex sync ''
    assert_eq $'docs\nnotes' "$RUN_STDOUT"

    mkdir -p "$SANDBOX/dirs/sub"
    __bash_shim plain rclonex add x -l "$SANDBOX/dirs/s"
    assert_eq "$SANDBOX/dirs/sub" "$RUN_STDOUT"

    __bash_shim plain rclonex edit docs --set SYNC
    assert_eq "SYNC_MODE=" "$RUN_STDOUT"
}

test_bash_shim_never_runs_the_typed_command() {
    __fixtures
    printf '#!/bin/sh\ntouch "%s/ran"\n' "$SANDBOX" > "$SANDBOX/rclonex"
    chmod +x "$SANDBOX/rclonex"

    __bash_shim plain ./rclonex sync ''

    assert_status 0
    assert_eq $'docs\nnotes' "$RUN_STDOUT"
    assert_no_file "$SANDBOX/ran"
}

test_bash_shim_with_bash_completion_keeps_key_value_words() {
    if [[ ! -f "$__BASH_COMPLETION" ]]; then
        printf 'skipped: %s not installed\n' "$__BASH_COMPLETION" >&2

        return 0
    fi

    __fixtures

    # Readline splits at = and :, as COMP_WORDBREAKS says.
    SHIM_LINE="rclonex edit docs --set SYNC_MODE=bi" __bash_shim bc rclonex edit docs --set SYNC_MODE = bi
    assert_status 0
    assert_eq "bisync" "$RUN_STDOUT"

    __bash_shim bc rclonex add x -r pc
    assert_eq "pcloud:" "$RUN_STDOUT"

    # A remote typed in full completes to itself, minus what readline keeps.
    SHIM_LINE="rclonex add x -r pcloud:" __bash_shim bc rclonex add x -r pcloud :
    assert_eq "" "$RUN_STDOUT"

    __bash_shim bc rclonex mount ''
    assert_eq $'films\nphotos' "$RUN_STDOUT"
}

# Runs _rclonex from completion/_rclonex in zsh -f for the given words,
# with compadd and _files stubbed: each candidate prints as [word suffix].
__zsh_shim() {
    ln -sf -- "$RCLONEX_REPO_DIR/rclonex" "$SANDBOX/bin/rclonex"

    cat > "$SANDBOX/shim.zsh" <<'SCRIPT'
compadd() {
    local suffix=" " name=""

    while (( $# )); do
        case "$1" in
            -S) suffix="$2"; shift 2 ;;
            -a) name="$2"; shift 2 ;;
            *) shift ;;
        esac
    done

    local word
    for word in "${(@P)name}"; do
        print -r -- "[$word$suffix]"
    done
}

_files() { print -r -- "_files $*"; }

fpath=("$SHIM_REPO/completion" $fpath)
autoload -Uz _rclonex

words=("$@")
CURRENT=$#
_rclonex
SCRIPT

    SHIM_REPO="$RCLONEX_REPO_DIR" run_cmd zsh -f "$SANDBOX/shim.zsh" "$@"
}

test_zsh_shim() {
    if ! command -v zsh > /dev/null 2>&1; then
        printf 'skipped: zsh not installed\n' >&2

        return 0
    fi

    __fixtures

    __zsh_shim rclonex sync ''
    assert_status 0
    assert_eq $'[docs ]\n[notes ]' "$RUN_STDOUT"

    __zsh_shim rclonex edit docs --set SYNC
    assert_status 0
    assert_eq "[SYNC_MODE=]" "$RUN_STDOUT"

    __zsh_shim rclonex add x -l ''
    assert_status 0
    assert_eq "_files -/" "$RUN_STDOUT"
}

main() {
    harness_main
}

main "$@"
