# 10 — `docs/split-readme`

`README.md` held every user-facing detail and was about to grow again with
`schedule`. This branch splits it by topic (D66). It changes no behavior.

| File | Change |
|---|---|
| `README.md` | Landing page: intro, requirements, install, quick start, a table of the doc pages, safety notes, license |
| `docs/configuration.md` | New: the former Configuration section (directory, pair ID, file format, keys, pair kinds, naming a mount, `rclonex.conf`) and the environment variables |
| `docs/commands.md` | New: the former Commands section, with a command index; stale mounts become a subsection of `mount and unmount` |
| `docs/services.md` | New: the former Services section and the `service` examples |
| `docs/advanced-features.md` | Stays in place; the mode table link points to `commands.md#sync` |
| `tests/test_readme.sh` → `tests/test_docs.sh` | Renamed (`git mv`); runs the `rclonex` examples of `README.md` and `docs/*.md` (not `docs/specs/`), and checks every relative link and `#anchor` |
| `CLAUDE.md`, `docs/specs/README.md` | Doc map, layout, and validation checklist name the new pages; D66 |

## Rules

- Section text moves unchanged, except for links that now cross pages.
- User docs live in `docs/` in lowercase. Uppercase names in the repo root
  stay for repository files (`README.md`, `LICENSE`, `AGENTS.md`,
  `CLAUDE.md`).
- A new feature gets its own page, `docs/<feature>.md`, linked from the
  README's documentation table (the next one is `docs/schedule.md`).
- `docs/specs/` is history: old specs keep the paths they were written with.

## Tests

`tests/test_docs.sh`:

- `test_every_doc_command_parses`: the former README test (D21), over
  `README.md` and `docs/*.md`.
- `test_relative_links_resolve`: every `[text](target)` that is not a URL
  points to an existing file, and a `#fragment` matches a heading of the
  target page (GitHub's anchor rules: lowercase, punctuation other than `-`
  and `_` dropped, spaces become `-`).
