# Theme

## Target files

- `.tmux.conf`
- `.bash.d/prompt.bash`
- `.vimrc`
- `theme/generated/fzf.sh`

## Usage

```bash
./theme/sync teal     # Save an explicit global color
./theme/sync         # Reapply the saved color (or teal on first install)
```

## Allowed options

| Theme    | Accent    | Selected  |
| -------- | --------- | --------- |
| `teal`   | `#1bafb5` | `#79bfc0` |
| `violet` | `#9180d8` | `#b1a5e5` |
| `orange` | `#d98d50` | `#e9b888` |
| `blue`   | `#1192e8` | `#75b8ed` |
| `red`    | `#da4e58` | `#ed9298` |
| `green`  | `#24a86a` | `#82cfaa` |
| `grey`   | `#999999` | `#cccccc` |


## tmux session color

Inside tmux, run `tcolor violet` to change only the current session's status bar.
The same seven variants are supported. Run `tcolor default` to inherit the
current global color again. New sessions inherit the global color set by
`./theme/sync <variant>` unless explicitly overridden.
`tsave` stores the session's variant by name and `tload` reapplies it, so a
restored session follows later theme color changes.
Snapshots also preserve each window's effective `pane-border-status` and
literal `pane-border-format`, restoring them only on that window. Older
snapshots without these fields inherit the current defaults.

Inside tmux, run `tpath` to show each pane's index and current directory above
the panes in the current window (`#{pane_index} #{pane_current_path}`). Run
`tpath off` to hide that window's pane border status. Other windows and global
options are unchanged; `tsave`/`tload` preserve this display per window.

The Bash and Zsh `fzf` functions read tmux's session accent and selected colors
at launch and override only fzf's highlight, prompt, pointer and selection
background. Other fzf colors remain global. Commands that execute the fzf
binary directly (outside the shell function) use the global theme.

Vim and Neovim read the session's accent and selected colors at startup and
again whenever their pane regains focus (tmux `focus-events`), so a running
editor follows `tcolor` once you switch back to it.

The selection is saved in `${XDG_CONFIG_HOME:-$HOME/.config}/dotfiles/theme` and is preserved by subsequent `./install` runs. On first upgrade, an existing generated tmux accent is detected and retained when no saved selection exists. `./install --dry-run` does not change the selection.
