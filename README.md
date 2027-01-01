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

After pulling, a clean checkout skips user installation when its last successful
state is unchanged. Each repository (including `private.d`) has independent
state under `${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/install`; the child
still pulls and checks its state when the parent skips. Dirty checkouts always
rerun. Failures and link conflicts return a nonzero status and are not cached;
dry runs never change the state. `--no-nix` has a separate success signature,
so it cannot satisfy a full installation. `--system` remains uncached.

Use `./install --force` to rerun an unchanged checkout, for example to repair
deleted links or changed external tools. `--force`, `--no-nix`, `--no-pull`, and
`--dry-run` also apply to the child. The signature includes the canonical
checkout path, commit, shared installer content, installation mode, relevant
environment paths, Nix/editor availability, and ignored `nix/local.env` content.
Other ignored files, installed tool versions, remote dependencies, and changes
to installed files are not tracked; use `--force` after such changes.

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

## draw.io to Mermaid

`bin/drawio-to-mermaid` uses Python 3's standard library to convert draw.io XML
into Markdown locally, without OCR, AI, network access, or API usage:

```bash
drawio-to-mermaid INPUT.drawio > /tmp/flow.md
```

The input is read only. Output contains only fenced Mermaid code blocks, one
per page. Page names, inferred connections, unresolved items, and design notes
are stored inside each block as `%%` line comments, which do not affect the
rendered diagram. Errors go to stderr with a nonzero exit status; no partial
Markdown is written on conversion errors.
No installation is needed when this checkout's `bin/` is on PATH.

Supports ordinary uncompressed and compressed `.drawio` pages and standalone
`mxGraphModel` XML. Preserves text (including HTML line breaks), edge labels,
explicit endpoints, arrow direction, dashed connections, duplicate edges,
parent/child containment, and custom attributes on draw.io object wrappers.
Text notes remain nodes or design notes. Appearance and embedded images are
not reproduced.

Within each parent, node definitions follow source top-left coordinates: top to
bottom, then left to right at the same height. Ties retain XML order; nodes
without usable geometry come last. This gives a simple source-position hint
without adding layout-only edges or groups. Mermaid still chooses the rendered
positions; definition order does not guarantee the original layout.

For missing endpoints with coordinates, inference uses distance to axis-aligned
shape bounding-box boundaries, with a maximum of **20 drawing units**. This is
conservative for ordinary grid-based diagrams and covers a one-grid gap of 10.
Candidates within 2 units of the nearest distance compete. If available, the
local segment toward the endpoint resolves competition only when one candidate
center has cosine alignment above 0.5 and exceeds the runner-up by more than
0.15. Explicit waypoints supply local direction; straight lines can also use
the opposite endpoint. Orthogonal routes without waypoints have no assumed
local direction. Confident inferred edges appear in Mermaid and are disclosed
with original cell IDs; ambiguous or unmatched edges are omitted and reported,
including their labels. Explicit endpoints always take precedence.

This reads stored structure, not visual meaning: inferred boundaries are
rectangles even for actors or ellipses. Containers are excluded as inferred
candidates, but explicit connections to them remain. Relative or rotated shape
geometry is reported and excluded from inference; nested absolute geometry is
translated by its parents. Draw.io automatic routing, swimlane header offsets,
ports, custom stencils, rich formatting, and semantic interpretation of images
are not reconstructed. Review inference and unresolved notes before using the
text as a system specification.

Run the focused CLI tests with `python3 tests/test_drawio_to_mermaid.py -q`.

The repository-managed sample is `tests/fixtures/drawio-to-mermaid/flow.drawio`.
For manual review, run:

```bash
bin/drawio-to-mermaid tests/fixtures/drawio-to-mermaid/flow.drawio > /tmp/flow.md
```

Expect six emitted edges, including a Zzzz-to-W_w edge, inferred A-to-XXX
and B-to-W_w edges (distances 20 and 10), and one unresolved edge leaving W_w.
Edge labels `first`, `second`, `Loop`, and `Abcde` are preserved.

## Mermaid to draw.io

`bin/mermaid-to-drawio` uses only Python 3's standard library to turn a rough
Mermaid flowchart from an AI conversation into editable draw.io XML locally:

```bash
bin/mermaid-to-drawio /tmp/flow.mmd > /tmp/flow.drawio
cat /tmp/flow.mmd | bin/mermaid-to-drawio - > /tmp/flow.drawio
```

Open the resulting file in draw.io to move nodes and edit labels and connectors.
The input file is unchanged. There is no service, model, rendering, or installation
step. Errors go to stderr with exit status 1 and no partial XML (shell redirection
still creates or truncates the destination, so choose a new output file).

Supported syntax is deliberately limited:

- Start with `flowchart` or `graph` and `TB`, `TD`, `BT`, `LR`, or `RL`.
  Raw Mermaid or exactly one fenced `mermaid` block is accepted; surrounding
  conversation prose is not.
- Use one statement per line, optionally ending with a semicolon. Blank lines
  and whole-line `%%` comments are ignored; directives and inline comments fail.
- Node IDs match `[A-Za-z_][A-Za-z0-9_]*`. Bare `A` uses its ID as its label;
  `A[Process]`, `A(Rounded)`, and `A{Decision}` define basic shapes. References
  may precede definitions. Conflicting label/shape redefinitions fail.
- Labels may be double quoted, including Unicode and syntax punctuation:
  `A["Read [input] & validate"]`. Use `#quot;`/`#34;` for literal quotes,
  `#amp;` or decimal entities such as `#38;` for escaped characters, and `<br/>`
  for line breaks. Other HTML tags and entity names are unsupported. Labels
  become plain editable text, without rich formatting.
- Edges support `-->`, `<--`, `<-->`, `---`, `-.->`, `-.-`, and `==>`;
  arrowheads, dashed lines, and thick arrows are preserved. Add a pipe label
  with `A -->|yes| B` or `A -->|"yes #124; maybe"| B`. Chains such as
  `A --> B --> C`, cycles, self-loops, and duplicate edges are retained.

For example:

```mermaid
flowchart TD
Start("Start") --> Check{Ready?}
Check -->|yes| Work["Do work<br/>Review result"]
Check -.->|no| Start
Work --> Done(Finish)
```

Nodes are spaced in first-reference order along the requested direction, with
edges attached to their actual endpoints. This deterministic layout is only a
starting point; branching, loops, and long labels may require manual adjustment.
Subgraphs/containment, multiple statements on one line, other node shapes, new
Mermaid shape syntax, grouped endpoints (`A & B`), text-between-dashes labels,
other edge types, styles/classes, interactions, and other diagram types are
unsupported and produce an error with a line number rather than dropping graph
structure. Comments are not exported: when feeding `drawio-to-mermaid` output,
review its unresolved/inference notes first; this command cannot recover edges
already omitted there.

Run `python3 tests/test_mermaid_to_drawio.py -q` for focused CLI checks, including
parseable XML and the existing draw.io fixture converted through Mermaid. The
existing converter checks remain `python3 tests/test_drawio_to_mermaid.py -q`.

## Prompt timestamps

Bash and Zsh prompts hide timestamps by default. Run `ptime` to toggle a
non-bold grey `[HH:MM:SS]` prefix using local time. The toggle affects only the
current shell; new shells start with timestamps hidden. No setting is saved.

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

## Neovim Markdown task delegation (optional)

Select a Markdown task in Visual mode and press `Space a d`. The installed
agent-config runtime handles selection extraction, structured Markdown
configuration, and the preview with `y`/`n` approval, then sends the reviewed
selection to a persistent CodeCompanion.nvim side chat inside Neovim.
Dotfiles only provides the mapping and loads the runtime on demand
from `~/.local/share/agent-config/nvim/lua/agent_config_delegate.lua`.

`bin/plan` forwards all arguments to agent-config's managed
`~/.local/bin/plan`. After the plan CLI is merged into agent-config's persistent
checkout, run `./install` there before using this launcher. Dotfiles does not
install that managed command.

A nonempty `AGENT_CONFIG_DELEGATE_RUNTIME` overrides that runtime directory.
`agent-task edit` (also used by `bin/plan edit`) supplies the absolute
`agent-config/deploy/nvim` path to its editor process, allowing development
worktree testing without a global installation. An unset or empty value uses
the default path above. Selection, chat setup, and sending remain in agent-config.

Install agent-config with its Neovim runtime to use this mapping. A missing
installation (including a dangling symlink) does not affect startup. Invoking
the mapping in that case shows installation guidance, leaves the buffer,
active selection, registers, and clipboard unchanged, and launches nothing.
Errors in an installed module are surfaced instead of treated as a missing
installation.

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

## Passive local app reading (macOS)

`app-read` reads text exposed by a running app's Accessibility (AX) interface.
Slack is the default and initial live validation target; other app names or
bundle IDs are accepted. App names starting with a dash are rejected.

```bash
app-read                       # Slack, plain text
app-read Slack --json          # Processed per-element text
app-read com.apple.TextEdit     # Another running app
app-read Slack --raw            # Original JSON, including IDs and coordinates
app-read --list                 # Running regular apps, including hidden apps
app-read --list --json
```

Requires macOS 14+, Python 3 and **Peekaboo v4.9.11** on PATH; other versions
are rejected before observation. Install the matching architecture archive from
[the release](https://github.com/openclaw/Peekaboo/releases/tag/v4.9.11), checking
its `checksums.txt`. Nix supplies Python on Darwin; otherwise install Python 3
separately (e.g. `brew install python`). The installer warns about missing macOS
dependencies without installing Peekaboo. Existing dotfiles PATH setup exposes
`bin/app-read`; Linux dependencies are unchanged and invocation exits immediately.
Grant Accessibility access to the executable/terminal macOS identifies. Screen
Recording permission is not required for this AX path. Start the target yourself.

The fixed observation is `peekaboo see --app APP --tree --no-screenshot --fresh
--json --no-remote`, using a subprocess argument array. It does not launch or
focus apps, click, type, scroll, capture screens, use OCR/AI, call Slack APIs or
transfer content. There is no arbitrary flag passthrough, service or monitoring.
In [v4.9.11 source](https://github.com/openclaw/Peekaboo/tree/96905c52e4231e8ee3b004500ffbafeb5ca3e7c0),
`SeeCommand+DetectionPipeline.swift` selects tree-only detection with
`shouldFocusWebContent: false`; `ElementDetectionService.swift` selects detached
`inspectReadOnlyElements`. `--no-remote` selects caller-local execution. Only the
observation subprocess receives `PEEKABOO_GAMEBRIDGE_MAX_MANIFEST_BYTES=0`:
[GameBridgeDetectionService.readManifest](https://github.com/openclaw/Peekaboo/blob/v4.9.11/Core/PeekabooAutomationKit/Sources/PeekabooAutomationKit/Services/GameBridge/GameBridgeDetectionService.swift)
returns nil before reading the manifest bytes with this limit (a freshness
metadata check can still occur), keeping other app targets on AX observation.

Processed output retains nonblank text and its role metadata per element:
`title`, `label`, `value`, `description`, `help`, `role`, `ax_role` and
`role_description`. It omits role-only rows, geometry, rendering paths, IDs and
capabilities. Combined body/author/time/channel fields stay together; separate
rows are never joined. The tagged `UIElementSummary` has no ancestry and
`DetectedElements.all` concatenates role buckets: order is **not** AX traversal
or conversation chronology. Unexposed relationships cannot be recovered. Window,
semantic scope and truncation remain visible; sparse/empty results have no active
fallback. `--raw` retains the original envelope, including IDs and stale paths.

Tree-only reads still call `storeDetectionResult`. The tagged
`SnapshotManager+Helpers.swift` uses `~/.peekaboo/snapshots` regardless of
`PEEKABOO_CONFIG_DIR`; no supported no-persistence option was found. Before
emitting content, app-read runs `peekaboo clean --snapshot RETURNED_ID --json
--no-remote` and requires confirmation of exactly one removal. It never prunes
other snapshots. Partial nonreusable results are cleaned upstream. This is
**transient persistence**, not zero writes: cache metadata/latest selection may
change, and interruption or malformed/error output may leave a snapshot. Cleanup
failure exits nonzero and names the known ID; retry only that exact scoped clean
command. Never use global pruning to recover an app-read result.

Live Slack checks below remain **unrun**: development ran on Linux without
Peekaboo. `python3 tests/test_app_read.py -q` exercises synthetic CLI envelopes,
arguments, subprocess environment isolation, per-element boundaries, omissions,
raw/list modes and cleanup/error handling; it does not prove real AX coverage.
On a Mac, run from this checkout with a known Slack message visible and the
terminal frontmost. Compare author/time/channel/body only where exposed together.

```bash
export PATH="$PWD/bin:$PATH"
peekaboo --version  # Must report Peekaboo 4.9.11.
app-read --list  # Slack appears with name, bundle ID and PID.
app-read Slack  # Known exposed text; terminal stays frontmost.
app-read Slack --json  # Same element boundaries; no IDs/coordinates.
app-read Slack --raw | python3 -c 'import json,pathlib,sys; d=json.load(sys.stdin)["data"]; s=d.get("snapshot_id"); assert s is None or not (pathlib.Path.home()/".peekaboo/snapshots"/s).exists(); print("Own snapshot absent; scope:",d.get("semantic_scope"),"truncation:",d.get("truncation"))'
python3 -c 'import pathlib,subprocess; root=pathlib.Path.home()/".peekaboo/snapshots"; files=lambda: {str(p.relative_to(root)) for p in root.rglob("*") if p.name=="snapshot.json" or p.suffix.lower() in (".png",".jpg",".jpeg")}; before=files(); subprocess.run(["app-read","Slack"],stdout=subprocess.DEVNULL,check=True); assert files()==before; print("Existing snapshot/image files preserved; no additions")'
before=$(peekaboo app list --json --no-remote | python3 -c 'import json,sys; print([a["pid"] for a in json.load(sys.stdin)["data"]["apps"] if a["is_active"]])'); app-read Slack >/dev/null && after=$(peekaboo app list --json --no-remote | python3 -c 'import json,sys; print([a["pid"] for a in json.load(sys.stdin)["data"]["apps"] if a["is_active"]])') && test "$before" = "$after"  # Exit 0, no focus change between samples.
```

Run without concurrent Peekaboo operations for the file comparison. Foreground
PID samples cannot exclude a transient focus change. Repeat with Slack hidden
(expect unchanged focus, possibly sparse text), then closed (expect nonzero, no
launch). In a disposable terminal without Accessibility permission, expect a
nonzero permission failure without a capture fallback. Other apps' live AX
coverage also remains unverified.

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
  warning; the remaining steps run, but installation exits unsuccessfully and
  does not record success. The same applies to plugin installation failures.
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

## Test branches with git seen

For a disposable test, run `git seen create feat/a feat/b`. It creates a
local `batch/<YYYYmmdd-HHMM>` worktree from local `main` (placed like
`gwt`), enables `rerere`, merges in argument order, and prints the path
and each branch's `Manual-check:` trailers. On a conflict it keeps the
worktree for manual resolution and prints the remaining branches. After
testing, run `git seen create --clean` to remove batch worktrees and
branches. Add `--force` to discard changes. The original `gbatch` creation
and cleanup commands still work. Never merge a batch branch into `main`.

For a persistent integration branch, put one local branch name per line in
`.seen-branches.txt` at the root of the **primary worktree**. Branch lists ignore
blank lines and leading or trailing spaces and tabs. Whitespace inside a
branch name is invalid. A `#` is literal anywhere, including in `#topic` and
`fix#42`. Unmarked branches integrate in file order. Both `git seen rebuild`
and `git seen watch` normally skip lines beginning with `:` after trimming.
The external `agent-seen-watch` treats `:topic` as a conflict label. From
startup it requests fixes from the responsible workers and monitors the
marked branches, including those already present in the list. Standalone
`git seen watch` removes missing active branches from the list.

Run `git seen edit` from any worktree or subdirectory to open the primary
worktree's `.seen-branches.txt` with `$EDITOR`.

Run `gwt` to select a branch with fzf or `gwt <branch>` to specify one.
Both use `gwt-path` to find or create the worktree. Inside tmux, they open
a new window unless a pane in the current session is already in that
worktree or a subdirectory. For an existing pane, selecting a branch with
fzf switches to that pane. Passing a branch name keeps focus unchanged.
Outside tmux, `gwt` changes the current shell's directory. Use
`gwt -c [branch]` to change directories even inside tmux.

Inside tmux, run `git seen open` from any worktree to open a window for
each unmarked branch in the primary list without switching to existing panes.

Run `git seen rebuild` from any worktree or subdirectory. It starts at the
committed local `main` and integrates the listed local tips in order using
`git merge-tree --write-tree` (Git 2.38+). An empty file selects only
`main`. Removing a branch also removes its contribution unless another
selected source contains it. A missing file, invalid source, or conflict
stops the rebuild before it changes `seen`. Fix the list or the source
branches and rerun.

A successful rebuild creates or fast-forwards the local `seen` branch to the
resulting tree. An identical tree keeps the current commit. If `seen` is
checked out, updating it requires a clean worktree. Keep independent changes
on a source branch because each rebuild derives the entire tree from the
selected sources. Other worktrees' staged and unstaged files stay in place.

`git seen watch` runs the same rebuild at startup and polls every three
seconds for changes to the primary list or local tips. It publishes `seen`
to `origin/seen` at startup and whenever the rebuilt tip differs from the
last tip published by this watcher, using an ordinary fast-forward push.
A conflict stops the watcher and preserves both target refs. A rejected
push leaves the local result available. Inspect the remote history before
restarting. Stop with Ctrl+C. Both commands share
`git-seen.lock` in the primary worktree's Git directory from reading inputs
through any push. If the lock is busy, `rebuild` fails immediately. The
watcher reports contention once and retries every three seconds until it
can read the inputs again. It releases the lock before waiting, so you
can run `git seen rebuild` then.
It reports the current tip once and stays quiet on unchanged polls. After a forced
kill, remove the lock directory only after checking that neither command is
running.

On a merge conflict, stderr and the primary Git directory's
`git-seen-conflict` contain `Seen conflict: <prefix-oid> <branch> <tip-oid>`
followed by `Seen source:` lines. The named branch failed against the
preceding prefix. Use the current invocation's output to distinguish a
fresh conflict from an old file. On a new conflict, `agent-seen-watch`
prefixes the failing entry with `:` and restarts `git seen watch` to publish
the remainder. When the marked branch changes, it retries that branch.

`git seen rebuild --try topic` requires a matching `:topic` and includes it
at its original position for that rebuild only. It checks all later active
sources too. A conflict leaves both refs unchanged. Success updates local
`seen` just like a normal rebuild. The command never edits the list or
pushes. Only after a successful retry does `agent-seen-watch` remove the
label and resume normal publication.

To resolve a conflict for `seen` alone, run
`git seen resolve <candidate-commit> <conflicting-branch> <tip-commit> <resolved-tree>`.
Copy the first three arguments from the same `Seen conflict:` line. Supply
the full tree ID from the same object store after verifying the resolution
in isolation. Start from the automatic merge tree, preserve all clean paths,
and change every conflicted path. Unchanged conflicts and standard conflict
markers are rejected. Review the result separately for correctness.

Under the rebuild lock, `resolve` checks the current ordered sources through
the conflict and reproduces the merge. A newer observation does not
invalidate an earlier matching one. Private local refs under `refs/git-seen/`
keep observations and resolutions reachable across garbage collection.
Reuse requires a conflict with the same ordered branch names, tips and
prefix tree, even if Git regenerated the prefix commit with a new timestamp.

`resolve` leaves branches and labels untouched and never pushes. Retry
`git seen rebuild --try topic` even at unchanged tips, using the excluded
branch, which can precede the conflicting branch. After success the external
watcher clears the label and normal `git seen watch` publishes only `seen`.

### Migrating existing batch workflows

Rename the primary worktree's `.gbatch-branches.txt` to `.seen-branches.txt`
when switching to fixed `seen`. If both files exist, reconcile their contents
first. Update tools that append or remove entries to use the new primary
file. Switch any downstream checkout or publication job that follows `dev`
to `seen` when ready. The legacy `gbatch-watch --target dev` still performs
incremental merges into an existing clean `dev` worktree when run from
`main`. It warns and skips missing branches, pushes completed changes to
`origin/dev`, and skips unchanged passes, including at startup.

Disposable batches have a separate, per-worktree `.seen-branches.txt` and
a legacy `.gbatch-branches.txt` symlink for older readers. `gbatch-merge`
and `gbatch-watch` read the new filename first and accept the old one when
opening an existing batch. `gbatch-merge` merges incrementally and warns
about missing branches. `gbatch-watch [<local-branch>...]` keeps its
per-worktree `gbatch-watch.lock`, conflict diagnostics and publication of
completed passes to the remote batch ref. Without arguments it starts with
`main` and reads the batch list in order, skipping duplicates. On startup
it can also publish a resolved local batch tip when the existing remote
branch is strictly behind. Resolve and commit a batch
conflict there before restarting. External batch recovery tools can
continue to use these commands and the batch worktree's own list.

## tmux restore commands

The shared Bash/Zsh configuration defines `tsave-all` (`tsave --all`) and
`tload-all` (`tload --all --skip-missing`). With no configuration, saving targets
all live sessions and restoring targets all saved sessions. To restrict both
commands, export a whitespace-separated list of session names:

```bash
export TMUX_BACKUP_SESSIONS="0 1"
```

`Ctrl-t`, then `Shift-s` also runs `tsave --all` in the background. The binding
uses the tmux session environment; export the variable before starting tmux,
or update a running server with `tmux set-environment -g TMUX_BACKUP_SESSIONS "0 1"`.

Unset or empty `TMUX_BACKUP_SESSIONS` uses the default all-session behavior. Explicit
session arguments to plain `tsave`/`tload` are unaffected by this variable.
Restoration reports and skips targets without a saved snapshot, continuing with
the others. Saved sessions are created when absent and restored in a detached
worker, starting the tmux server if necessary, without attaching the invoking
terminal or switching clients attached to other sessions. If no snapshots exist,
`tload-all` reports this without starting a server. The normal restore confirmation
remains; use `tload-all -y` to skip it. Plain `tload` still fails if any snapshot
is missing.

When migrating from private Bash configuration, remove its old `tsave-all` and
`tload-all` alias definitions after loading the shared configuration. Replace
`TMUX_SESSIONS="0 1"` with `export TMUX_BACKUP_SESSIONS="0 1"` to retain that restriction,
or remove it to use the default all-session behavior. The shared module loads
after private startup settings and overrides the old aliases; updating private
configuration requires a separate local edit.

`tload` relaunches `vi`, `vim`, `nvim`, `bob`, `claude`, and `codex` by default.
To relaunch specific saved argument lists, set a JSON array of argv arrays:

```bash
export TLOAD_EXTRA_ARGV='[["tool","serve","--port","3000"],["tool","watch"]]'
```

Each entry must be a nonempty array of strings with a nonempty executable
(`argv[0]`); NUL characters are not supported. Matching compares the entire saved
argv literally, including `argv[0]`: `tool` and `/usr/bin/tool` differ, and argument
order and count must match. An exact match relaunches the full argv with shell
escaping, including literal metacharacters and executable shell keywords. Exact
matches take precedence over name-only defaults, including built-in commands.
On mismatch, the built-in list and Bob handling remain unchanged. Unset, empty,
or `[]` adds no entries. Invalid JSON or entry shapes fail before restoration
changes sessions. Preview and the detached worker inherit this setting; lazy
activation uses the already staged command.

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

## Ordinary tmux activity history

The repository tmux config enables event-driven metadata history by default.
It runs `tmux-activity install` when loaded, assigns a random server-instance
UUID in `@activity_server`, and replaces index 90 of its hooks on each reload.
Existing renumber, status, and lazy activation hooks at index 0 remain intact.
A server restart gets a new UUID even when tmux reuses `$0`, `@0`, or `%0`.
No installation or reload is performed merely by checking out this change.

`~/.local/state/tmux/activity/trace.log` contains timestamped JSON Lines. It
uses the same locked rotation writer as snapshot diagnostics: 2 MiB per file,
plus `.1` through `.4` (about 10 MiB total), mode 0600, append across restarts.
The directory also contains a mode-0600 last-observation cache and lock for
each socket-path hash. A replacement server overwrites that socket's cache;
caches for abandoned socket paths are not automatically deleted. There is no
polling daemon. Structural hooks query current metadata; they never read the
terminal or process arguments.

`created`, `changed`, and `closed` records identify the `server`, object `kind`
and stable `id`. Session names, window names/indexes and session links, pane
indexes/window IDs/names, current cwd, and tmux's foreground command *name* are
included where applicable. Panes shared through linked windows retain all
session links. `@tload_trace` contributes `tload_invocation` while that option
is available; earlier staging operations and changes after it is removed may
not carry it. The same invocation can be looked up in the snapshot trace.

`source: observed` and `observed_at` describe a live tmux query; `previous`
contains the preceding observation. `source: cached` on closure deliberately
retains the last metadata and its original observation time, even though the
object is gone. `shell_observed` / `shell_at`, when present, preserve a newer
shell observation separately from the last tmux query. `trigger` and `targets`
identify the hook that prompted a query, **not proof of which command caused
all resulting differences**. Notifications can be delayed and rapid changes
can coalesce; objects created and destroyed between observations can be missed.
Commands without a usable tmux hook (notably `swap-window`) become visible
only at the next hooked observation; an intervening swap back can be missed.
Pane swaps and window moves do emit supported notifications. No current value
is invented from a missing object.

The Zsh module adds `preexec`, `precmd`, `chpwd`, and `zshexit` hooks alongside
existing hooks, once per top-level interactive pane shell. It records
`command-start`, `command-finish`, `cwd-changed`, and `shell-exit`, including
shell PID, per-shell sequence, pane ID, cwd, and a conservative first-word
command name. For example, `cd` in an existing pane and `nvim` launch/return
are visible. Arguments, assignments, expansions and compound syntax are not
saved: unsupported first words produce an empty command name; pipelines,
wrappers, functions and aliases are not resolved to their child executables.
Finish means the shell returned to its prompt, not necessarily that all child
processes exited (for example a suspended or background job).

Shell hooks launch short-lived asynchronous writers rather than waiting for
Python/tmux at each prompt. There is still process-launch overhead. JSON order
is writer arrival order: `occurred_at` is the shell's Unix-seconds timestamp,
while `time` is write time; match start/finish by server, pane, shell PID and
sequence. `observed` is supplied by Zsh; `cached` is separately labelled tmux
context at write time and can be null after closure. Exit status is the status
available to the shell hook, which other shell hooks can affect. New pane
shells load this module normally; an already-running shell needs its module
loaded after the tmux config is enabled.

```bash
# Read-only inspection, including cached closure metadata.
tail -n 40 ~/.local/state/tmux/activity/trace.log
server_id=PASTE_SERVER_UUID
pane_id='%0'
cat ~/.local/state/tmux/activity/trace.log* | jq -s --arg server "$server_id" --arg pane "$pane_id" 'map(select(.server == $server and (.pane_id == $pane or .metadata.id == $pane))) | sort_by(.time)[]'
# See installed hooks and this server's identity without changing them.
tmux show-hooks -g
tmux show-hooks -gw
tmux show-options -gqv @activity_server
```

This is a bounded observation history, not a complete process audit or recovery
system. Crash, SIGKILL, `kill-server`, and normal termination of the **last
session/server** may prevent final hooks or asynchronous writes. An unavailable
query records `observation-unavailable` when its writer still runs; it does not
invent closures. Nested shells, non-Zsh shells, shell `exec`, background children
and activity inside applications have incomplete or no shell events. There is
no application waiting-state detection and no buffer recovery. Pane titles,
terminal contents, arbitrary argv and environment values are excluded; names,
cwd paths and executable names may still be personal. Metadata containing ASCII
record/field separators (0x1e/0x1f) is unsupported and fails observation with a
diagnostic rather than guessing fields. Retention can remove earlier context.
