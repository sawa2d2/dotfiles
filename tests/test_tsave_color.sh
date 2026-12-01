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

bash "$ROOT/bin/tmux-bin/tsave" colored > /dev/null
bash "$ROOT/bin/tmux-bin/tsave" plain > /dev/null
[[ $(jq -r .color "$TMP/.local/state/tmux/sessions/colored.json") == violet ]]
[[ $(jq -r .color "$TMP/.local/state/tmux/sessions/plain.json") == null ]]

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
python3 "$ROOT/bin/tmux-bin/tmux-session" apply colored
[[ $(option colored @color_variant) == violet ]]
[[ $(option colored @color_bg) == "$expected_bg" ]]

python3 "$ROOT/bin/tmux-bin/tmux-session" apply plain
[[ -z $(option plain @color_variant) && -z $(option plain @color_bg) ]]

# default clears the recorded variant.
bash "$ROOT/bin/tcolor" -t colored default
[[ -z $(option colored @color_variant) ]]

echo 'PASS: tsave saves single, multiple, and current sessions; tload reapplies colors'
