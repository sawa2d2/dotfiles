#!/usr/bin/env bash
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
TMP=$(mktemp -d)
SOCKET="$TMP/tmux"
VIMRC=${VIMRC:-$ROOT/home/.vimrc}
trap 'tmux -S "$SOCKET" kill-server 2>/dev/null || true; rm -rf "$TMP"' EXIT
export HOME="$TMP" XDG_CONFIG_HOME="$TMP/config" XDG_DATA_HOME="$TMP/data" XDG_STATE_HOME="$TMP/state"
unset TMUX TMUX_PANE
git init -q "$TMP/repo"
branch=$(git -C "$TMP/repo" symbolic-ref --short HEAD)

tmux -S "$SOCKET" -f /dev/null new-session -d -x 32 -y 16 -c "$TMP/repo" "nvim --cmd 'set noloadplugins rtp^=$ROOT/home/.config/nvim' -u '$VIMRC' -i NONE"
send() { tmux -S "$SOCKET" send-keys "$1" Enter; sleep 0.2; }
screen() { tmux -S "$SOCKET" capture-pane -p; }
send ':RenameTab alpha-very-long'
send ':tabnew | RenameTab 日本語-very-long'
send ':tabnew | RenameTab gamma-very-long'
out=$(screen)
[[ $out == *"($branch)"* ]] || { printf 'Git branch missing:\n%s\n' "$out" >&2; exit 1; }
[[ $out == *alpha-very-long* && $out == *日本語-very-long* && $out == *gamma-very-long* ]] || { printf 'Missing wrapped tabs:\n%s\n' "$out" >&2; exit 1; }
[[ $(printf '%s\n' "$out" | head -1) == *alpha-very-long* && $(printf '%s\n' "$out" | sed -n '2p') == *日本語-very-long* && $(printf '%s\n' "$out" | sed -n '3p') == *gamma-very-long* ]] || { printf 'Tabs did not wrap to three rows:\n%s\n' "$out" >&2; exit 1; }
send ':set mouse=a'
send ':lua vim.api.nvim_input_mouse("left","press","",0,0,5)'
send ":call writefile([string(tabpagenr())], '$TMP/selected')"
[[ $(cat "$TMP/selected") == 1 ]] || { printf 'Mouse selection failed\n' >&2; exit 1; }
send ':tablast'
send ':tabprevious'
send ':tabclose'
out=$(screen)
[[ $out == *alpha-very-long* && $out == *gamma-very-long* && $out != *日本語-very-long* ]] || { printf 'Tab close failed:\n%s\n' "$out" >&2; exit 1; }
tmux -S "$SOCKET" resize-window -x 70 -y 16
sleep 0.3
out=$(screen)
[[ $(printf '%s\n' "$out" | head -1) == *alpha-very-long*gamma-very-long* ]] || { printf 'Resize failed:\n%s\n' "$out" >&2; exit 1; }
send ':hi TabLineSel guifg=#00ff00 guibg=#000000'
send ':hi TabLine guifg=#0000ff guibg=#000000'
colored=$(tmux -S "$SOCKET" capture-pane -p -e)
[[ $colored == *$'\033[38;2;0;255;0m'* && $colored == *$'\033[38;2;0;0;255m'* ]] || { printf 'Selected or inactive tab color missing\n' >&2; exit 1; }
send ':hi DotTabError guifg=#ff0000 guibg=#000000'
send ':lua vim.diagnostic.set(vim.api.nvim_create_namespace("test"),0,{{lnum=0,col=0,message="error",severity=vim.diagnostic.severity.ERROR}})'
colored=$(tmux -S "$SOCKET" capture-pane -p -e)
[[ $colored == *$'\033[38;2;255;0;0m'* ]] || { printf 'Diagnostic color missing\n' >&2; exit 1; }
send ':call setline(1, "modified")'
out=$(screen)
[[ $out == *"gamma-very-long *"* ]] || { printf 'Modified marker missing:\n%s\n' "$out" >&2; exit 1; }
send ':RenameTab ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789'
tmux -S "$SOCKET" resize-window -x 32 -y 16
sleep 0.3
out=$(screen)
[[ $(printf '%s' "$out" | tr -d '\n') == *ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789* ]] || { printf 'Long name was not fully rendered:\n%s\n' "$out" >&2; exit 1; }
printf 'PASS: rendered tabs wrap, switch, close, and resize\n'
export TEST_ROOT="$ROOT" TEST_VIMRC="$VIMRC" TEST_ERRORS="$TMP/errors"
cat > "$TMP/operations.vim" <<'VIM'
execute 'set rtp^=' . fnameescape($TEST_ROOT . '/home/.config/nvim')
execute 'source' fnameescape($TEST_VIMRC)
RenameTab target
tabnew
RenameTab source
sleep 100m
call setline(1, 'unsaved')
let g:source = bufnr('%')
MoveToTab target
sleep 100m
call assert_equal(1, tabpagenr('$'))
call assert_equal('target', t:dotfiles_tab_name)
call assert_equal(1, getbufvar(g:source, '&modified'))
only
sleep 100m
call assert_equal(2, winnr('$'))
tabnew
sleep 100m
let g:other = bufnr('%')
call setline(1, 'keep')
quit
sleep 100m
call assert_equal(1, tabpagenr('$'))
call assert_equal(1, getbufvar(g:other, '&modified'))
if !empty(v:errors)
  call writefile(v:errors, $TEST_ERRORS)
  cquit
endif
qa!
VIM
nvim --headless -u NONE -i NONE -S "$TMP/operations.vim" || { cat "$TEST_ERRORS" >&2; exit 1; }
printf 'PASS: MoveToTab, only, and quit preserve buffers\n'
