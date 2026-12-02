#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
TMP=$(mktemp -d)
SOCKET="$TMP/s"
trap 'tmux -S "$SOCKET" kill-server 2> /dev/null || true; rm -rf "$TMP"' EXIT

# Route every tmux call, including those from the scripts, to a private server.
mkdir "$TMP/bin"
printf '#!/bin/sh\nexec %s -S %s "$@"\n' "$(command -v tmux)" "$SOCKET" > "$TMP/bin/tmux"
chmod +x "$TMP/bin/tmux"
export PATH="$TMP/bin:$PATH" HOME="$TMP" DOTPATH="$ROOT"
unset TMUX
# Stand in for the generated theme, which defines the global foreground.
printf 'set -g base-index 1\nsetw -g pane-base-index 1\nset -g @color_fg "#ffffff"\n' > "$TMP/tmux.conf"

tmux -f "$TMP/tmux.conf" new-session -d -s colored
tmux new-session -d -s plain
option() { tmux show-options -qv -t "$1" "$2"; }

# tcolor -t targets a session from outside tmux and records its variant.
bash "$ROOT/bin/tcolor" -t colored violet
[[ $(option colored @color_variant) == violet ]]
expected_bg=$(option colored @color_bg)
[[ -n $expected_bg ]]

# Different windows keep their own borders, including literal format whitespace.
border_format=$'  #[fg=green]#{pane_index}: #{pane_title}\t"quoted" \\ ; 雪\nnext\n\n'
tmux set-option -w -t colored:1 pane-border-status top
tmux set-option -w -t colored:1 pane-border-format "$border_format"
tmux split-window -d -h -t colored:1
tmux new-window -d -t colored:2 -n bottom
tmux set-option -w -t colored:2 pane-border-status bottom
tmux set-option -w -t colored:2 pane-border-format ''
tmux new-window -d -t colored:3 -n inherited
tmux show-options -gwv pane-border-format > "$TMP/global-format"

bash "$ROOT/bin/tmux-bin/tsave" colored > /dev/null
bash "$ROOT/bin/tmux-bin/tsave" plain > /dev/null
[[ $(jq -r .color "$TMP/.local/state/tmux/sessions/colored.json") == violet ]]
[[ $(jq -r .color "$TMP/.local/state/tmux/sessions/plain.json") == null ]]
[[ $(jq -r '.windows[]."pane-border-status"' "$TMP/.local/state/tmux/sessions/colored.json") == $'top\nbottom\noff' ]]
printf '%s' "$border_format" > "$TMP/format"
jq -j '.windows[0]."pane-border-format"' "$TMP/.local/state/tmux/sessions/colored.json" > "$TMP/saved-format"
cmp "$TMP/format" "$TMP/saved-format"
[[ $(jq -r '.windows[1]."pane-border-format"' "$TMP/.local/state/tmux/sessions/colored.json") == '' ]]

# Multiple numeric session names are saved together, including their colors.
for session in 1 2 3; do
  tmux new-session -d -s "$session"
done
bash "$ROOT/bin/tcolor" -t 2 violet
bash "$ROOT/bin/tmux-bin/tsave" 1 2 3 > "$TMP/multiple.out"
[[ $(wc -l < "$TMP/multiple.out") -eq 3 ]]
for session in 1 2 3; do
  [[ $(jq -r .session "$TMP/.local/state/tmux/sessions/$session.json") == "$session" ]]
  [[ $(find "$TMP/.local/state/tmux/sessions/history/$session" -name '*.json' | wc -l) -eq 1 ]]
done
[[ $(jq -r .color "$TMP/.local/state/tmux/sessions/2.json") == violet ]]

# No arguments still save the current session when invoked inside tmux.
tmux new-session -d -s current
tmux run-shell -t current "bash '$ROOT/bin/tmux-bin/tsave' > '$TMP/current.out' 2>&1"
[[ $(jq -r .session "$TMP/.local/state/tmux/sessions/current.json") == current ]]

# Other actions still reject multiple sessions before changing anything.
if python3 "$ROOT/bin/tmux-bin/tmux-session" apply colored plain > "$TMP/error.out" 2>&1; then
  echo 'FAIL: apply accepted multiple sessions' >&2
  exit 1
fi
[[ $(cat "$TMP/error.out") == *'only save accepts multiple sessions'* ]]

# Restoring recreates the session and reapplies the saved variant.
tmux set-option -u -t colored @color_variant
tmux set-option -u -t colored @color_bg
old_id=$(tmux display-message -p -t colored '#{session_id}')
bash "$ROOT/bin/tmux-bin/tload" -y colored > "$TMP/restore.out"
for ((attempt = 0; attempt < 100; attempt++)); do
  [[ $(tmux display-message -p -t colored '#{session_id}') == "$old_id" ]] || break
  sleep 0.05
done
[[ $(tmux display-message -p -t colored '#{session_id}') != "$old_id" ]]
[[ $(option colored @color_variant) == violet ]]
[[ $(option colored @color_bg) == "$expected_bg" ]]
[[ $(tmux show-options -wv -t colored:1 pane-border-status) == top ]]
[[ $(tmux show-options -wv -t colored:2 pane-border-status) == bottom ]]
[[ $(tmux show-options -wv -t colored:3 pane-border-status) == off ]]
printf '%s\n' "$border_format" > "$TMP/expected-format"
tmux show-options -wv -t colored:1 pane-border-format > "$TMP/restored-format"
cmp "$TMP/expected-format" "$TMP/restored-format"
[[ $(tmux show-options -wv -t colored:2 pane-border-format) == '' ]]
tmux show-options -wv -t colored:3 pane-border-format > "$TMP/inherited-format"
cmp "$TMP/global-format" "$TMP/inherited-format"
[[ $(tmux show-options -Awv -t plain pane-border-status) == off ]]
[[ $(tmux show-options -gwv pane-border-status) == off ]]
tmux show-options -gwv pane-border-format > "$TMP/current-global-format"
cmp "$TMP/global-format" "$TMP/current-global-format"

# Old snapshots omit both fields and retain the current inherited defaults.
jq 'del(.windows[]."pane-border-status", .windows[]."pane-border-format")' \
  "$TMP/.local/state/tmux/sessions/plain.json" > "$TMP/old.json"
mv "$TMP/old.json" "$TMP/.local/state/tmux/sessions/plain.json"
tmux set-option -gw pane-border-status bottom
tmux set-option -gw pane-border-format 'legacy #{pane_index}'
python3 "$ROOT/bin/tmux-bin/tmux-session" apply plain
[[ -z $(option plain @color_variant) && -z $(option plain @color_bg) ]]
[[ $(tmux show-options -Awv -t plain pane-border-status) == bottom ]]
[[ $(tmux show-options -Awv -t plain pane-border-format) == 'legacy #{pane_index}' ]]
[[ $(tmux show-options -wv -t colored:1 pane-border-status) == top ]]
[[ $(tmux show-options -wv -t colored:3 pane-border-status) == off ]]

# default clears the recorded variant.
bash "$ROOT/bin/tcolor" -t colored default
[[ -z $(option colored @color_variant) ]]

echo 'PASS: tsave saves single, multiple, and current sessions; tload restores colors and per-window pane borders, including old snapshots'
