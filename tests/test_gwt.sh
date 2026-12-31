#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'tmux -S "$tmp/socket" kill-server 2>/dev/null || true; rm -rf -- "$tmp"' EXIT
export HOME="$tmp" SHELL=/bin/sh GIT_CONFIG_GLOBAL=/dev/null PATH="$root/bin/git:$PATH"
unset TMUX TMUX_PANE
source "$root/home/.shell.d/zz-fzf-git.sh"
git init -qb main "$tmp/main"
cd "$tmp/main"
git -c user.name=T -c user.email=t@example.invalid commit -qm base --allow-empty
git remote add origin https://example.invalid/team/repo.git
git branch feat/a
git branch b
trees="$HOME/worktrees/team/repo"

tmux -S "$tmp/socket" -f /dev/null new-session -d -s test
TMUX="$tmp/socket,$(tmux -S "$tmp/socket" display-message -p '#{pid}'),0"
export TMUX
panes() { tmux list-panes -s -F '#{window_id} #{pane_id} #{window_active} #{pane_active} #{pane_current_path}'; }
check_paths() {
  local expected
  expected=$(printf '%s\n' "$tmp/main" "$@" | sort)
  [[ $(git worktree list --porcelain | sed -n 's/^worktree //p' | sort) == "$expected" ]]
  [[ $(tmux list-panes -s -F '#{pane_current_path}' | sort) == "$expected" ]]
  [[ $(tmux list-windows | wc -l) -eq $(($# + 1)) ]]
}
gwt feat/a
[[ $PWD == "$tmp/main" ]]
check_paths "$trees/feat/a"
tmux select-window -t :0
before=$(panes)
gwt feat/a
check_paths "$trees/feat/a"
[[ $(panes) == "$before" ]]

printf ' feat/a \n\n:ignored\n\tb' > .seen-branches.txt
cd "$trees/feat/a"
echo wrong > .seen-branches.txt
git seen open
check_paths "$trees/feat/a" "$trees/b"
tmux select-window -t :0
before=$(panes)
git seen open
check_paths "$trees/feat/a" "$trees/b"
[[ $(panes) == "$before" ]]

git branch pick-me
FZF_DEFAULT_OPTS=--filter=pick-me gwt
check_paths "$trees/feat/a" "$trees/b" "$trees/pick-me"
[[ $PWD == "$trees/feat/a" ]]
target_pane=$(tmux display-message -p '#{pane_id}')
tmux split-window -c "$tmp/main"
tmux select-window -t :0
FZF_DEFAULT_OPTS=--filter=pick-me gwt
[[ $(tmux display-message -p '#{pane_id}') == "$target_pane" ]]
[[ $(tmux list-panes -s | wc -l) -eq 5 && $(tmux list-windows | wc -l) -eq 4 ]]
tmux select-window -t :0
before=$(panes)
gwt -c b
[[ $PWD == "$trees/b" ]]
FZF_DEFAULT_OPTS=--filter=pick-me gwt -c
[[ $PWD == "$trees/pick-me" && $(panes) == "$before" ]]

unset TMUX
gwt feat/a
[[ $PWD == "$trees/feat/a" ]]
FZF_DEFAULT_OPTS=--filter=pick-me gwt
[[ $PWD == "$trees/pick-me" ]]
