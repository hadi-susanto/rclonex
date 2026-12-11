# 06 — `feature/whiptail` (dropped)

**Dropped (D37).** This step planned a whiptail dialog backend for
`lib/prompt.sh`. It was dropped before implementation:

- whiptail draws on the terminal's alternate screen, so while a dialog is
  open everything printed before it is hidden.
- Most rclonex prompts confirm or correct something printed just before:
  `sync` prints the plan (which files get deleted where) and then asks
  `Proceed?`; `add` and `edit` print validation errors and then ask again.
  With a dialog the user would answer without seeing that output.
- Unlike Mint Provisioner, whose interactive sessions are mostly menus,
  rclonex prompts are few and short, so dialogs add little.

Instead, branch `chore/drop-whiptail`:

| File | Change |
|---|---|
| `lib/prompt.sh` | holds the `read` prompts directly; no backend selection |
| `lib/__prompt-basic.sh` | removed (merged into `prompt.sh`) |
| `AGENTS.md`, `lib/AGENTS.md`, `cmd/AGENTS.md`, `tests/AGENTS.md`, `CLAUDE.md`, `README.md` | no private backends, no `RCLONEX_PROMPT` |
| `tests/test_prompt.sh`, `tests/lib/harness.sh` | backend selection tests and the `RCLONEX_PROMPT` unset removed |

`RCLONEX_PROMPT` is no longer read; a value left in the environment is
ignored.
