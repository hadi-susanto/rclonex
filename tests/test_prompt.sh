#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# Writes a driver that sources prompt.sh, runs one ask_* call with its
# stdout captured to $SANDBOX/prompt.stdout, and reports status and result.
__make_driver() {
    use_lib log

    cat > "$SANDBOX/drive.sh" <<'EOF'
set -euo pipefail
source "$RCLONEX_LIB/prompt.sh"
result="${DRIVE_RESULT-unchanged}"
status=0
"$@" >"$SANDBOX/prompt.stdout" || status=$?
printf '\nstatus=%s result=%s\n' "$status" "$result" >&2
EOF
}

__drive() {
    local input="$1"
    shift

    __make_driver
    run_tty "$input" bash "$SANDBOX/drive.sh" "$@"
}

__assert_stdout_unused() {
    assert_eq "" "$(cat "$SANDBOX/prompt.stdout")" "prompt wrote to stdout"
}

test_sourcing_without_terminal_succeeds() {
    use_lib log

    # shellcheck disable=SC2016 # expanded by the inner bash
    run_cmd bash -c 'set -euo pipefail; source "$RCLONEX_LIB/prompt.sh"; echo loaded'

    assert_status 0
    assert_eq loaded "$RUN_STDOUT"
}

test_every_function_returns_2_without_terminal() {
    local result="unchanged"

    use_lib prompt

    run_cmd ask_text "Name" "" result
    assert_status 2
    assert_contains "$RUN_STDERR" "Cannot ask without a terminal"

    run_cmd ask_confirm "Sure?"
    assert_status 2

    run_cmd ask_choice "Pick" result a b
    assert_status 2

    assert_eq unchanged "$result"
}

test_confirm_yes_no_and_defaults() {
    __drive $'y\n' ask_confirm "Proceed?" 0
    assert_status 0
    assert_contains "$RUN_STDOUT" "Proceed? [y/N]"
    assert_contains "$RUN_STDOUT" "status=0"

    __drive $'NO\n' ask_confirm "Proceed?" 1
    assert_contains "$RUN_STDOUT" "Proceed? [Y/n]"
    assert_contains "$RUN_STDOUT" "status=1"

    __drive $'\n' ask_confirm "Proceed?" 1
    assert_contains "$RUN_STDOUT" "status=0"

    __drive $'\n' ask_confirm "Proceed?"
    assert_contains "$RUN_STDOUT" "status=1"
    __assert_stdout_unused
}

test_confirm_asks_again_on_invalid_answer() {
    __drive $'maybe\nyes\n' ask_confirm "Proceed?" 0

    assert_contains "$RUN_STDOUT" "Please answer y or n."
    assert_contains "$RUN_STDOUT" "status=0"
}

test_confirm_ctrl_d_cancels() {
    __drive $'\004' ask_confirm "Proceed?" 1

    assert_contains "$RUN_STDOUT" "status=1"
}

test_text_returns_answer_through_nameref() {
    __drive $'hello world\n' ask_text "Name" "" result

    assert_contains "$RUN_STDOUT" "status=0 result=hello world"
    __assert_stdout_unused
}

test_text_keeps_default_when_accepted() {
    __drive $'\n' ask_text "Name" "preset" result

    assert_contains "$RUN_STDOUT" "status=0 result=preset"
}

test_text_ctrl_d_cancels_and_keeps_result() {
    __drive $'\004' ask_text "Name" "" result

    assert_contains "$RUN_STDOUT" "status=1 result=unchanged"
}

test_choice_returns_item_and_asks_again_on_invalid_input() {
    __drive $'0\nabc\n9\n2\n' ask_choice "Sync mode" result none push pull

    assert_contains "$RUN_STDOUT" "1) none"
    assert_contains "$RUN_STDOUT" "3) pull"
    assert_contains "$RUN_STDOUT" "Please enter a number from 1 to 3."
    assert_contains "$RUN_STDOUT" "status=0 result=push"
    __assert_stdout_unused
}

test_choice_enter_keeps_the_preselected_item() {
    export DRIVE_RESULT=push

    __drive $'\n' ask_choice "Sync mode" result none push pull

    assert_contains "$RUN_STDOUT" "2) push (current)"
    assert_contains "$RUN_STDOUT" "Enter = 2"
    assert_contains "$RUN_STDOUT" "status=0 result=push"
}

test_choice_preselected_item_can_be_changed() {
    export DRIVE_RESULT=push

    __drive $'3\n' ask_choice "Sync mode" result none push pull

    assert_contains "$RUN_STDOUT" "status=0 result=pull"
}

test_choice_without_current_item_still_requires_a_number() {
    export DRIVE_RESULT=other

    __drive $'\n2\n' ask_choice "Pick" result a b

    assert_not_contains "$RUN_STDOUT" "(current)"
    assert_contains "$RUN_STDOUT" "Please enter a number from 1 to 2."
    assert_contains "$RUN_STDOUT" "status=0 result=b"
}

test_valid_text_asks_until_the_validator_accepts() {
    __make_driver
    # Accepts only answers ending in its first argument ("ok"), so the empty
    # answer is rejected.
    # shellcheck disable=SC2016 # expanded by the driver
    sed -i '1a __ends_with() { [[ "$2" == *"$1" ]] || { echo "rejected:$2" >&2; return 1; }; }' "$SANDBOX/drive.sh"

    run_tty $'\nbad\nok\n' bash "$SANDBOX/drive.sh" ask_valid_text "Value" "" result __ends_with ok

    assert_contains "$RUN_STDOUT" "rejected:"
    assert_contains "$RUN_STDOUT" "rejected:bad"
    assert_contains "$RUN_STDOUT" "status=0 result=ok"
    __assert_stdout_unused
}

test_valid_text_retries_start_from_the_initial_text() {
    __make_driver
    # shellcheck disable=SC2016 # expanded by the driver
    sed -i '1a __ends_with() { [[ "$2" == *"$1" ]] || { echo "rejected:$2" >&2; return 1; }; }' "$SANDBOX/drive.sh"

    run_tty $'x\nok\n' bash "$SANDBOX/drive.sh" ask_valid_text "Value" "pre-" result __ends_with ok

    assert_contains "$RUN_STDOUT" "rejected:pre-x"
    assert_contains "$RUN_STDOUT" "status=0 result=pre-ok"
}

test_valid_text_ctrl_d_cancels() {
    __make_driver
    sed -i '1a __never() { return 1; }' "$SANDBOX/drive.sh"
    run_tty $'\n\004' bash "$SANDBOX/drive.sh" ask_valid_text "Value" "" result __never

    assert_contains "$RUN_STDOUT" "status=1 result=unchanged"
}

test_choice_ctrl_d_cancels() {
    __drive $'\004' ask_choice "Pick" result a b

    assert_contains "$RUN_STDOUT" "status=1 result=unchanged"
}

main() {
    harness_main
}

main "$@"
