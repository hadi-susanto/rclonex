# Tab completion

Press Tab to complete rclonex's commands, actions, options, option values,
and pair names, in bash and zsh. Pairs are offered only where the command
accepts them:

```text
$ rclonex sy<Tab>                  → sync
$ rclonex sync <Tab>               → documents  notes        (sync pairs)
$ rclonex mount <Tab>              → onedrive  photos        (mount pairs)
$ rclonex service <Tab>            → disable  enable  restart  status
$ rclonex schedule disable <Tab>   → documents               (pairs with a schedule)
$ rclonex add x --sync-mode <Tab>  → bisync  copy-pull  copy-push  ...
$ rclonex edit notes --set SY<Tab> → SYNC_MODE=
```

## Bash

`install.sh` sets it up: it links `completion/rclonex.bash` from the clone
into `~/.local/share/bash-completion/completions/rclonex`
(`$BASH_COMPLETION_USER_DIR/completions` or
`$XDG_DATA_HOME/bash-completion/completions` when set), where the
`bash-completion` package loads it on the first Tab. Open a new terminal
after installing.

Without the installer, link it yourself:

```bash
mkdir -p ~/.local/share/bash-completion/completions
ln -s ~/apps/rclonex/completion/rclonex.bash ~/.local/share/bash-completion/completions/rclonex
```

Without the `bash-completion` package (most desktop distributions install
it), add this line to `~/.bashrc` instead. Commands, pairs, options, and
paths still complete; values after `=` or `:` (such as
`--set SYNC_MODE=bi`) may not:

```bash
source ~/apps/rclonex/completion/rclonex.bash
```

## Zsh

Add the clone's `completion` directory to `fpath` before `compinit` in
`~/.zshrc` (the installer prints this line with your clone's path):

```zsh
fpath=(~/apps/rclonex/completion $fpath)
autoload -Uz compinit && compinit
```

If it does not show up in a new terminal, remove zsh's cache and try again:
`rm -f ~/.zcompdump*`.

## What is completed

| Where | Candidates |
|---|---|
| `sync`, `schedule enable` | sync pairs (with `SYNC_MODE`) |
| `mount`, `unmount`, `service enable` | mount pairs (without `SYNC_MODE`) |
| `service disable\|restart\|status` | pairs with a mount service |
| `schedule disable\|restart\|status` | pairs with a schedule |
| `edit`, `remove`, `check` | every pair |
| `log` | every pair, plus names that only have a unit left |
| `-` | the command's long options not given yet (`-y` and other short forms work, but are not listed) |
| `--sync-mode`, `--cache-mode`, `--schedule` | their values |
| `--local`, `--cache-dir`, `--filter-from` | directories or files |
| `--remote` | your rclone remotes (`rclone listremotes`) |
| `edit --set` | `KEY=`, then the value for keys with fixed values (`SYNC_MODE`, `MOUNT_CACHE_MODE`, `SCHEDULE_AC_POWER`, `SCHEDULE`) |
| `edit --unset` | the keys set in the file |
| after `--` (`sync`, `mount`, `log`) | file names |

Not completed: the path after a remote's `name:` (that would need network
access), paths after `--set KEY=`, and rclone's or journalctl's own options
after `--`.

Completion runs `rclonex __complete`, a hidden command that only reads your
pair files, `rclonex.conf`, and the unit directory. It never runs
`systemctl` or touches the network; only `--remote` runs
`rclone listremotes`, which reads the local rclone config.

## Uninstall

`install.sh --uninstall` removes the bash completion link when it points
into an rclonex clone. Remove the `fpath` line from `~/.zshrc` yourself.
