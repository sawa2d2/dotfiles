# dotfiles

## Install dotfiles

Requires Git.

```bash
curl -fsSL https://raw.githubusercontent.com/sawa2d2/dotfiles/main/bootstrap.sh | bash
```

Clones into `~/dotfiles` (override with `DOTFILES_DIR`) and installs symlinks. Existing Git checkouts are reused without pulling; other existing destinations are not overwritten.

`./install` also installs nvm v0.40.8 if `~/.nvm` is absent. Existing nvm directories are left untouched; Node.js versions are not installed automatically. Bash and Zsh load nvm from the shared shell initialization. To install Node.js explicitly, run `nvm install --lts` in a new shell.

`./install` first runs `git pull` when the current branch is `main` and has an
upstream, and stops if pulling fails. On any other branch, or on `main` without
an upstream, it automatically skips pulling and installs the local checkout.
Use `./install --no-pull` to skip pulling on `main`. This also works with `--system`.
`--dry-run` always skips pulling. Other installation steps may still download
dependencies.

## Optional Intel Turbo Boost setting (Linux)

`etc/tempfiles.d/no-turbo.conf` configures systemd-tmpfiles to set
`intel_pstate/no_turbo` to `1`. This is intended for an explicitly selected
Linux PC, such as a Linux Mint 21.3 system with an Intel Core i9-13900K and
`intel_pstate` active. It disables Turbo Boost when the tmpfiles rule is
applied. `./install` does not install this system-wide setting.

To opt in on the target PC, from this repository run:

```bash
sudo install -D -m 0644 etc/tempfiles.d/no-turbo.conf /etc/tmpfiles.d/no-turbo.conf
sudo systemd-tmpfiles --create /etc/tmpfiles.d/no-turbo.conf
```

The second command applies the setting immediately. The installed rule applies
again when systemd-tmpfiles processes the configuration at boot.

## private.d

To manage private dotfiles separately, create a `private.d/` repository next to this repository's `home/` directory:

```text
dotfiles/
├── home/
└── private.d/
    ├── home/
    │   └── .config/
    └── install -> ../install
```

Link the parent installer from `private.d/`, put private settings under `private.d/home/`, and run:

```bash
ln -s ../install private.d/install
cd private.d
./install
```

The installer links files under `home/` into `$HOME`. If private settings require extra setup, add an optional `install-extra` script.

A symlinked `install` marks a child repository: its `home/.bashrc` and `home/.zshrc` are not linked into `$HOME`. Source these from the parent shell configuration when needed. This applies to nested child repositories as well.

## Worktree commands on PATH

In interactive Bash and Zsh, while the current directory is inside a checkout
or linked worktree of `sawa2d2/local-ai`, `sawa2d2/dotfiles` or
`sawa2d2/agent-config`, that worktree's `bin/` comes first on PATH (so `ai`
runs the worktree's `bin/ai`); it is removed again when leaving. Repositories
are recognized by their `origin` remote; other repositories' `bin/` is never
added, nor is that of a worktree whose root or `bin/` is owned by another user. To trust more, set space-separated entries in `private.d`:

```bash
DOTFILES_WORKTREE_BIN_REPOS='github.com/sawa2d2/other-repo'
```

## VS Code User Settings

`./install` links `home/.config/vscode/settings.json` and `extensions.json` to the VS Code User directory:

- Ubuntu/Linux: `~/.config/Code/User/settings.json`
- macOS: `~/Library/Application Support/Code/User/settings.json`

If an existing regular `settings.json` is present, it is moved to an available
`settings.json.backup` (or numbered backup) before the shared settings are linked.
Existing settings are **replaced**, not merged; review the backup to retain any
personal preferences. Re-running `./install` updates an existing symlink without
creating another backup.

## Vim / Neovim project sessions

Vim and Neovim automatically restore the previous session for the current
Git worktree or, outside Git, the current directory. Starting with an explicit
file (such as `vim main.py`) restores the same session, then opens that file\nin a new tab while preserving the restored layout.
The Git worktree is determined from the file path when supplied, even if Vim
was launched outside the repository. On exit, sessions save open files, tabs,
split windows, and editing positions.

Sessions live in `~/.local/state/dotfiles/vim-sessions/`, not in the project.
Vim and Neovim use separate session files. Different directories outside Git
have independent sessions; directories within one Git worktree share a session.
Inside Git, Vim changes its working directory to the worktree root on startup,
even when launched from a subdirectory or with a file path. Session restoration
cannot override that root directory.
Unsaved buffer contents and running terminal processes are **not** preserved;
save your files before quitting.

## Neovim Git diff

In Normal mode, `Space g d` opens Diffview's repository-wide changed-file list
and diff in a separate tab. It compares the merge base of local `main` and
`HEAD` against `HEAD` (`main...HEAD`), like a GitHub PR comparison; staged,
unstaged, and untracked changes are excluded. Press the same keys in the
Diffview tab to close it and return to the original editing window, preserving
its tabs, splits, and unsaved buffers. Plain `gd` is unchanged.

The repository is selected from the current file, or the working directory for
an unnamed/special buffer. A missing local `main`, repository, or plugin is
reported without fetching or choosing another base. For another comparison,
use e.g. `:DiffviewOpen origin/main...HEAD` or `:DiffviewOpen develop...HEAD`;
`:DiffviewClose` also closes the view. Bare `:DiffviewOpen` retains the plugin's
working-tree comparison default.

Install the plugin with `./install-nvim-plugins` without Nix, or apply the
updated Home Manager configuration through the usual Nix installation workflow.
Restart Neovim after installation.

## Neovim Japanese input (optional)

Neovim switches the IME to an ASCII/off state when leaving Insert mode and
restores the previous state on the next InsertEnter. This is implemented by
`home/.config/nvim/plugin/ime-switch.lua` and only activates when a supported
command is installed. `./install` installs none of them, except `macism` on
macOS when it uses Nix:

- macOS: `./install` provides `macism` via Nix when Nix is used; otherwise
  install it with `brew tap laishulu/homebrew && brew install macism`.
  The ASCII input source defaults to `com.apple.keylayout.ABC`; check the ID by
  running `macism` while using English input. If it differs, set
  `let g:dotfiles_ime_ascii_source = 'YOUR_INPUT_SOURCE_ID'` in your Neovim
  configuration.
- Linux (Fcitx5): ensure `fcitx5-remote` is installed and available in PATH.
  The plugin saves whether Fcitx5 was active, turns it off on InsertLeave,
  then reactivates it on InsertEnter.
- Linux (IBus, used when `fcitx5-remote` is absent): the plugin switches the
  engine with `ibus engine`. The ASCII engine defaults to `xkb:jp::jpn` (JIS
  keyboard layout); on a US layout set
  `let g:dotfiles_ime_ascii_source = 'xkb:us::eng'`. `ibus list-engine` shows
  the available engine names.

Without those commands, the plugin is inert. A terminal's IME can intercept
uncommitted Japanese text before Neovim receives keystrokes, so finish or
cancel an active conversion before leaving Insert mode. `Ctrl+C` is mapped to
`Esc` in Insert mode, so it switches the IME as well.

## Installing dependencies

### Nix installation

Install Nix on macOS or Linux using the official multi-user installer:

```bash
curl -L https://nixos.org/nix/install | sh -s -- --daemon
```

Open a new terminal and verify the installation:

```bash
nix --version
```

Reference: [Nix installation guide](https://nix.dev/install-nix).

### Packages and editor plugins

`./install` is the single entry point; it never installs Nix itself.

- With Nix installed, it runs `nix/apply`, so `nix/home.nix` provides the
  packages and the Vim/Neovim plugins. `./install --dry-run` only builds the
  configuration (`nix/apply --dry-run`). A failed apply is reported as a
  warning and the rest of the installation continues.
- Without Nix, it runs `install-nvim-plugins` and `install-vim-plugins`, which
  clone only the plugins that are missing. Packages are not installed.
- `./install --no-nix` skips both, e.g. on a machine with Nix where Home
  Manager should not be used.

Keep the plugin lists in `nix/home.nix` and the installers in sync.

## iTerm2 configuration (macOS)

In iTerm2, open **Settings → General → Settings**, enable **Load settings from a custom folder or URL**, and select this repository's `iterm2/` directory. Enable **Save changes to folder when iTerm2 quits** to keep the configuration in sync.

This is configured directly in iTerm2; `./install` is not involved.

Note: VS Code uses `.vscode/extensions.json` for workspace extension recommendations. A file in the User directory is not equivalent and does not automatically install or recommend extensions globally.

## Plain Git diffs

Use a leading `-p` with `git df`, `git dfh`, `git dfn`, `git dfm`, or
`git dfu` to disable the pager, color, and external diff tools, like
`git diffplain`. For example, `git dfm -p` includes the branch's committed,
staged, unstaged, and untracked changes since its merge base with `origin/main`;
`git dfn -p 2` compares `HEAD~2` with `HEAD~1`.

Without `-p`, display and comparison scopes stay the same. `dfm` pages its
combined output once. `df` and `dfh` forward diff arguments and pathspecs;
`dfn` accepts its optional commit number followed by diff arguments/pathspecs.
Use `--` before pathspecs (for example, `git df -p -- -p` to inspect a file
named `-p`). `dfm` and `dfu` accept only the optional leading `-p`.
This convenience option does not change native `git diff -p`, which means
patch output. The `diffplain` alias remains available.

## Batch testing branches

`gbatch feat/a feat/b` creates a local `batch/<YYYYmmdd-HHMM>` branch from
`main` in a new worktree (placed like `gwt`), enables `rerere` so resolved
conflicts are reused when the batch is rebuilt, and merges the branches in
order. It prints the worktree path and each branch's `Manual-check:` commit
trailers as a checklist. On a conflict it stops and leaves the worktree for
resolution. After testing, squash-merge each branch with `gfinish` and run
`gbatch --clean` (`--force` to discard changes) to remove batch worktrees and
branches. Batch branches are never pushed or merged into `main`.

## tmux snapshot diagnostics

`tsave [session ...]` and `tload [-y] [session ...]` append timestamped JSON Lines
records to `~/.local/state/tmux/sessions/trace.log`. Each invocation has a unique
`invocation` ID (also printed by save/restore), shared across all requested
sessions, the detached restore worker, and later lazy window activation. The
`pid`, `action`, and `session` fields distinguish processes and targets.
`process_complete` means that process finished; `worker_launched` only means the
frontend dispatched restoration. Look for `apply_complete` for each target,
then `activation_complete` as deferred windows are selected. `process_failed`
includes the exception type, message, and stack locations without local values.

Records include requested and resolved session identities, window/pane IDs,
cwd and fallback decisions, command names and allowlisted relaunch choices,
snapshot paths, sizes, SHA-256 hashes, saved timestamps, history copies/pruning,
and staging/replacement decisions. Saved command arguments, environment values,
terminal contents, and pane border formats are excluded. Paths and session/window
names can still be personal; review logs before sharing them.

Logs rotate at 2 MiB, keeping `trace.log` plus `trace.log.1` through `.4`
(newest archive first), approximately 10 MiB total. Concurrent writers share a
lock so records and rotation stay intact. Logs have mode 0600; `trace.lock` is
persistent. New runs append rather than erase earlier diagnostic history.
The old `restore.log` is no longer written or automatically deleted.

```bash
# Recent events (works in Bash and Zsh on macOS and Linux).
tail -n 40 ~/.local/state/tmux/sessions/trace.log
# Copy an invocation ID from output or a log record; inspect all retained parts.
trace_id=PASTE_INVOCATION_ID
cat ~/.local/state/tmux/sessions/trace.log* | jq -s --arg id "$trace_id" 'map(select(.invocation == $id)) | sort_by(.time)[]'
```

A missing `apply_complete` or `activation_complete` can also mean a process was
killed or the server disappeared before completion; check the last event for
that invocation. Finite retention may remove early parts of an older invocation.
