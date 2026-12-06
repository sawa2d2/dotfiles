#!/usr/bin/env bash
# shellcheck disable=SC2016 # Vim expressions are expanded by Vim
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
TMP=$(mktemp -d)
SOCKET="$TMP/s"
trap 'tmux -S "$SOCKET" kill-server 2> /dev/null || true; rm -rf "$TMP"' EXIT

# Route every tmux call, including Vim's, to a private server.
mkdir -p "$TMP/bin" "$TMP/dotfiles/theme"
printf '#!/bin/sh\nexec %s -S %s "$@"\n' "$(command -v tmux)" "$SOCKET" > "$TMP/bin/tmux"
chmod +x "$TMP/bin/tmux"
export PATH="$TMP/bin:$PATH" HOME="$TMP" DOTPATH="$ROOT" XDG_CONFIG_HOME="$TMP/.config"
unset TMUX TMUX_PANE

# .vimrc reads the generated theme from ~/dotfiles; generate it there (violet).
cp "$ROOT/theme/sync" "$ROOT/theme/colors.sh" "$TMP/dotfiles/theme/"
bash "$TMP/dotfiles/theme/sync" violet > /dev/null
tmux -f "$TMP/dotfiles/theme/generated/tmux.theme.conf" new-session -d -s plain
tmux new-session -d -s colored
# A checkout's command must use its own palette even with another DOTPATH.
mkdir -p "$TMP/stale/theme"
printf 'echo "stale palette used" >&2; return 1\n' > "$TMP/stale/theme/colors.sh"
DOTPATH="$TMP/stale" bash "$ROOT/bin/tcolor" -t colored grey > /dev/null
# Installed copies of bin/ still find the palette through DOTPATH.
mkdir -p "$TMP/copied-bin/tmux-bin"
cp "$ROOT/bin/tcolor" "$TMP/copied-bin/"
cp "$ROOT/bin/tmux-bin/tmux-status-windows" "$TMP/copied-bin/tmux-bin/"
bash "$TMP/copied-bin/tcolor" -t colored grey > /dev/null

fail() {
  printf 'FAIL: %s\n--- output ---\n%s\n' "$1" "${out:-}" >&2
  exit 1
}
# Print the Visual and DotStatusMode backgrounds Vim ends up with in the
# session's pane; extra Ex commands ($2...) run before printing.
colors_in() {
  local pane editor=${EDITOR_CMD:-vim}
  pane=$(tmux display-message -p -t "$1" '#{pane_id}')
  shift
  local args=()
  for cmd in "$@"; do args+=(-c "$cmd"); done
  TMUX_PANE=$pane run_editor "$editor" "${args[@]}" \
    -c 'call writefile([synIDattr(hlID("Visual"), "bg#", "gui") . " " . synIDattr(hlID("DotStatusMode"), "bg#", "gui")], $OUT)'
}
# Run headless with the repo's .vimrc and print what it wrote to $OUT.
run_editor() {
  local editor=$1
  shift
  rm -f "$TMP/out"
  OUT="$TMP/out" "$editor" -Nu "$ROOT/home/.vimrc" -i NONE -es "$@" -c 'qa!' < /dev/null > /dev/null 2>&1 || true
  cat "$TMP/out" 2> /dev/null
}

for EDITOR_CMD in vim nvim; do
  command -v "$EDITOR_CMD" > /dev/null || continue
  export EDITOR_CMD
  # A session without tcolor keeps the global theme.
  out=$(colors_in plain)
  [[ $out == '#b1a5e5 #9180d8' ]] || fail "$EDITOR_CMD: global colors"
  # A tcolor session is followed at startup.
  out=$(colors_in colored)
  [[ $out == '#cccccc #999999' ]] || fail "$EDITOR_CMD: session colors at startup"
  # A later tcolor is picked up when the pane regains focus.
  out=$(colors_in colored 'call system("tmux set-option -t colored @color_accent \"#24a86a\"; tmux set-option -t colored @color_selected \"#82cfaa\"")' 'doautocmd FocusGained')
  [[ $out == '#82cfaa #24a86a' ]] || fail "$EDITOR_CMD: session colors on focus"
  bash "$ROOT/bin/tcolor" -t colored grey > /dev/null
done

# Inspect effective Markdown syntax highlights, including heading markers.
cat > "$TMP/markdown.vim" <<'VIM'
colorscheme default
new
call setline(1, ['# One', '## Two', '### Three', '#### Four', '##### Five', '###### Six', 'plain text'])
setlocal syntax=markdown
let s:before = map(range(3, 7), 'hlget(synIDattr(synID(v:val, strlen(getline(v:val)), 1), "name"), 1)')
source ~/dotfiles/theme/generated/vim.theme.vim
for s:line in [1, 2]
    for s:column in [1, strlen(getline(s:line))]
        let s:id = synIDtrans(synID(s:line, s:column, 1))
        call assert_equal('1', synIDattr(s:id, 'bold', 'gui'))
        call assert_equal(s:line == 1 ? '#393939' : '', synIDattr(s:id, 'bg#', 'gui'))
        call assert_equal(s:line == 2 ? '1' : '', synIDattr(s:id, 'underline', 'gui'))
        call assert_equal(synIDattr(hlID('Normal'), 'fg#', 'gui'), synIDattr(s:id, 'fg#', 'gui'))
    endfor
endfor
call assert_equal(s:before, map(range(3, 7), 'hlget(synIDattr(synID(v:val, strlen(getline(v:val)), 1), "name"), 1)'))
call writefile(empty(v:errors) ? ['PASS'] : v:errors, $OUT)
VIM
if command -v nvim > /dev/null; then
  out=$(run_editor nvim -S "$TMP/markdown.vim")
  [[ $out == PASS ]] || fail 'Neovim: Markdown heading highlights'
fi

# Outside tmux nothing is queried.
out=$(run_editor vim -c 'call writefile([synIDattr(hlID("DotStatusMode"), "bg#", "gui")], $OUT)')
[[ $out == '#9180d8' ]] || fail 'outside tmux'

echo 'PASS: Vim and Neovim follow the tmux session color set by tcolor'
