#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
TMP=$(mktemp -d)
SOCKET="$TMP/s"
trap 'tmux -S "$SOCKET" kill-server 2> /dev/null || true; rm -rf "$TMP"' EXIT

# Route the command and its subprocesses to a private server and configuration.
mkdir "$TMP/bin"
printf '#!/bin/sh\nexec %s -S %s "$@"\n' "$(command -v tmux)" "$SOCKET" > "$TMP/bin/tmux"
chmod +x "$TMP/bin/tmux"
export PATH="$TMP/bin:$PATH" HOME="$TMP/home.test"
mkdir -p "$HOME/relative/path" "$HOME-other"
unset TMUX TMUX_PANE
tmux -f /dev/null new-session -d -s test
tmux new-window -t test:1
tmux set-option -w -t test:1 pane-border-status bottom
tmux set-option -w -t test:1 pane-border-format 'other #{pane_title}'
tmux show-options -gwv pane-border-status > "$TMP/global-status"
tmux show-options -gwv pane-border-format > "$TMP/global-format"

# Invoke from window 0 even though window 1 is selected in the session.
run_tpath() {
  tmux run-shell -t test:0 "TMUX_PANE='#{pane_id}' '$ROOT/bin/tmux-bin/tpath' $* > '$TMP/output' 2>&1; echo \$? > '$TMP/result'"
}
run_tpath
[[ $(cat "$TMP/result") == 0 ]]
[[ $(tmux show-options -wv -t test:0 pane-border-status) == top ]]
border_format=$(tmux show-options -wv -t test:0 pane-border-format)

# Render the installed format against real pane working directories.
for directory in "$HOME" "$HOME/relative/path" "$HOME-other" /tmp; do
  tmux respawn-pane -k -t test:0 -c "$directory" 'sleep 60'
  # shellcheck disable=SC2088 # Expected output contains a literal tilde.
  case "$directory" in
    "$HOME") expected='~' ;;
    "$HOME/relative/path") expected='~/relative/path' ;;
    *) expected=$directory ;;
  esac
  [[ $(tmux display-message -p -t test:0 '#{E:pane-border-format}') == "0 $expected" ]]
done

run_tpath
[[ $(cat "$TMP/result") == 0 ]]
[[ $(tmux show-options -wv -t test:0 pane-border-status) == off ]]
[[ $(tmux show-options -wv -t test:0 pane-border-format) == "$border_format" ]]

tmux set-option -w -t test:0 pane-border-status bottom
run_tpath
[[ $(cat "$TMP/result") == 0 ]]
[[ $(tmux show-options -wv -t test:0 pane-border-status) == off ]]
[[ $(tmux show-options -wv -t test:0 pane-border-format) == "$border_format" ]]

for args in off invalid 'off extra'; do
  run_tpath "$args"
  [[ $(cat "$TMP/result") == 2 ]]
  [[ $(cat "$TMP/output") == 'Usage: tpath' ]]
  [[ $(tmux show-options -wv -t test:0 pane-border-status) == off ]]
done

[[ $(tmux show-options -wv -t test:1 pane-border-status) == bottom ]]
[[ $(tmux show-options -wv -t test:1 pane-border-format) == 'other #{pane_title}' ]]
tmux show-options -gwv pane-border-status > "$TMP/current-global-status"
tmux show-options -gwv pane-border-format > "$TMP/current-global-format"
cmp "$TMP/global-status" "$TMP/current-global-status"
cmp "$TMP/global-format" "$TMP/current-global-format"

if "$ROOT/bin/tmux-bin/tpath" > "$TMP/output" 2>&1; then
  echo 'FAIL: tpath accepted invocation outside a tmux pane' >&2
  exit 1
fi
[[ $(cat "$TMP/output") == 'tpath: run inside tmux' ]]

echo 'PASS: tpath abbreviates HOME, toggles current-window paths and rejects arguments without affecting other windows or global options'
