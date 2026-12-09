# 06 — `feature/whiptail`

Adds the whiptail prompt backend and completes backend selection in
`prompt.sh`. No command changes: commands already use only `ask_text`,
`ask_confirm` and `ask_choice`.

## Files

| File | Change |
|---|---|
| `lib/__prompt-whiptail.sh` | new |
| `lib/prompt.sh` | full selection rules |
| `README.md`, `CLAUDE.md` | mention `RCLONEX_PROMPT=whiptail` and the automatic selection |

## `lib/prompt.sh` selection

Decided once, when the file is sourced. It never fails and never reads input.

1. `RCLONEX_PROMPT=basic` → basic.
2. `RCLONEX_PROMPT=whiptail` → whiptail when `command -v whiptail`
   succeeds, otherwise warn and use basic.
3. `RCLONEX_PROMPT` set to anything else → warn, then apply rule 4.
4. Automatic: whiptail when it is installed, `[[ -t 0 && -t 1 ]]`, and
   `TERM` is set and not `dumb`. Otherwise basic.
5. Source exactly one backend.

## `lib/__prompt-whiptail.sh`

A private backend: no guard and no environment checks of its own. Same
signatures and return codes as the basic backend.

| Function | whiptail call |
|---|---|
| `ask_text <prompt> <default> <result_name>` | `--inputbox "$prompt" H W "$default"` |
| `ask_confirm <prompt> [default]` | `--yesno`, adding `--defaultno` when the default is `0` |
| `ask_choice <prompt> <result_name> <item>...` | `--menu "$prompt" H W N` with the tags `1..N` and the items as descriptions; maps the chosen tag back to its item |

- Answers are captured with `3>&1 1>&2 2>&3` inside the function. stdout is
  never written to.
- Exit statuses: whiptail 0 means OK, 1 means Cancel or No, and 255 means
  Esc. 1 and 255 both map to return 1. The nameref is not changed on cancel.
- When stdin is not a TTY, log an error and return 2. Check this on every
  call, as the basic backend does.
- Size: `tput lines`/`tput cols` with a fallback of 20×70. Width is capped at
  the terminal width minus 4. Height grows with the item count, up to the
  terminal height minus 4.
- No custom colors. `NEWT_COLORS` from the environment is kept.
- Titles: `--title rclonex`.

## Tests (`tests/test_prompt_whiptail.sh`)

Each item below is a test case run under the step 1 harness. This branch adds `whiptail` to the sandbox mock list.

- Selection matrix with a mock `whiptail` on `PATH`: forced basic, forced
  whiptail with and without the binary, a bogus value, auto with and without
  a pty, `TERM=dumb`, `TERM` unset. Assert on the active backend through a
  backend-specific function marker, or by observing which mock gets called.
- The mock `whiptail` answers OK, Cancel and Esc for each function. Expect
  return codes 0/1/1, the nameref set only on OK, and nothing on stdout
  (capture stdout and assert it is empty).
- `ask_choice` returns the item text, not the tag.
- Run `add` through a pty with the mock whiptail: the same pair file is
  produced as with the basic backend.
- Sourcing `prompt.sh` with no TTY succeeds, and `sync -y` still works.
