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
ln -s "$ROOT/home/.tmux.conf" "$HOME/.tmux.conf"
tmux -f "$HOME/.tmux.conf" new-session -d -s test
tmux new-window -t test:2
tmux set-option -w -t test:2 pane-border-status bottom
tmux set-option -w -t test:2 pane-border-format 'other #{pane_title}'
tmux show-options -gwv pane-border-status > "$TMP/global-status"
tmux show-options -gwv pane-border-format > "$TMP/global-format"

# Invoke from window 1 even though window 2 is selected in the session.
run_tpath() {
  tmux run-shell -t test:1 "TMUX_PANE='#{pane_id}' '$ROOT/bin/tmux-bin/tpath' $* > '$TMP/output' 2>&1; echo \$? > '$TMP/result'"
}
[[ $(tmux show-options -Awv -t test:1 pane-border-status) == top ]]
border_format=$(tmux show-options -Awv -t test:1 pane-border-format)

# Render both the default and toggled-on formats against real directories.
check_rendering() {
  for directory in "$HOME" "$HOME/relative/path" "$HOME-other" /tmp; do
    tmux respawn-pane -k -t test:1 -c "$directory" 'sleep 60'
    # shellcheck disable=SC2088 # Expected output contains a literal tilde.
    case "$directory" in
      "$HOME") expected='~' ;;
      "$HOME/relative/path") expected='~/relative/path' ;;
      *) expected=$directory ;;
    esac
    [[ $(tmux display-message -p -t test:1 '#{E:pane-border-format}') == "1 $expected" ]]
  done
}
check_rendering

run_tpath
[[ $(cat "$TMP/result") == 0 ]]
[[ $(tmux show-options -wv -t test:1 pane-border-status) == off ]]
[[ $(tmux show-options -Awv -t test:1 pane-border-format) == "$border_format" ]]

run_tpath
[[ $(cat "$TMP/result") == 0 ]]
[[ $(tmux show-options -wv -t test:1 pane-border-status) == top ]]
[[ $(tmux show-options -wv -t test:1 pane-border-format) == "$border_format" ]]
check_rendering

tmux set-option -w -t test:1 pane-border-status bottom
run_tpath
[[ $(cat "$TMP/result") == 0 ]]
[[ $(tmux show-options -wv -t test:1 pane-border-status) == off ]]
[[ $(tmux show-options -wv -t test:1 pane-border-format) == "$border_format" ]]

for args in off invalid 'off extra'; do
  run_tpath "$args"
  [[ $(cat "$TMP/result") == 2 ]]
  [[ $(cat "$TMP/output") == 'Usage: tpath' ]]
  [[ $(tmux show-options -wv -t test:1 pane-border-status) == off ]]
done

[[ $(tmux show-options -wv -t test:2 pane-border-status) == bottom ]]
[[ $(tmux show-options -wv -t test:2 pane-border-format) == 'other #{pane_title}' ]]
tmux show-options -gwv pane-border-status > "$TMP/current-global-status"
tmux show-options -gwv pane-border-format > "$TMP/current-global-format"
cmp "$TMP/global-status" "$TMP/current-global-status"
cmp "$TMP/global-format" "$TMP/current-global-format"

if "$ROOT/bin/tmux-bin/tpath" > "$TMP/output" 2>&1; then
  echo 'FAIL: tpath accepted invocation outside a tmux pane' >&2
  exit 1
fi
[[ $(cat "$TMP/output") == 'tpath: run inside tmux' ]]

echo 'PASS: pane paths default to visible, abbreviate HOME, and toggle per window without affecting other windows or global options'
