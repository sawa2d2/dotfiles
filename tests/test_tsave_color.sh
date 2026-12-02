#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
TMP=$(mktemp -d)
TMP=$(cd "$TMP" && pwd -P)
TMUX_BIN=$(command -v tmux)
SOCKET="$TMP/s"
trap 'tmux -S "$SOCKET" kill-server 2> /dev/null || true; rm -rf "$TMP"' EXIT

# Route every tmux call, including those from the scripts, to a private server.
mkdir "$TMP/bin"
printf '#!/bin/sh\nexec %s -S %s "$@"\n' "$TMUX_BIN" "$SOCKET" > "$TMP/bin/tmux"
chmod +x "$TMP/bin/tmux"
export PATH="$TMP/bin:$PATH" HOME="$TMP" DOTPATH="$ROOT"
unset TMUX TMUX_PANE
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
  tmux rename-window -t "=$session:1" "saved-$session"
done
bash "$ROOT/bin/tcolor" -t 2 violet
bash "$ROOT/bin/tmux-bin/tsave" 1 2 3 > "$TMP/multiple.out"
[[ $(wc -l < "$TMP/multiple.out") -eq 3 ]]
for session in 1 2 3; do
  [[ $(jq -r .session "$TMP/.local/state/tmux/sessions/$session.json") == "$session" ]]
  [[ $(jq -r '.windows[0].name' "$TMP/.local/state/tmux/sessions/$session.json") == "saved-$session" ]]
  [[ $(find "$TMP/.local/state/tmux/sessions/history/$session" -name '*.json' | wc -l) -eq 1 ]]
done
[[ $(jq -r .color "$TMP/.local/state/tmux/sessions/2.json") == violet ]]

# No arguments still save the current session when invoked inside tmux.
tmux new-session -d -s current
tmux run-shell -t current "bash '$ROOT/bin/tmux-bin/tsave' > '$TMP/current.out' 2>&1"
[[ $(jq -r .session "$TMP/.local/state/tmux/sessions/current.json") == current ]]

# Missing snapshots and cancellation must leave all live sessions untouched,
# without creating absent sessions from empty state.
id_1=$(tmux display-message -p -t '=1:' '#{session_id}')
id_3=$(tmux display-message -p -t '=3:' '#{session_id}')
tmux rename-window -t '=1:1' dirty-1
tmux rename-window -t '=3:1' dirty-3
tmux kill-session -t '=2'
tmux new-session -d -s 999
id_999=$(tmux display-message -p -t '=999:' '#{session_id}')
if bash "$ROOT/bin/tmux-bin/tload" -y 1 2 999 > "$TMP/error.out" 2>&1; then
  echo 'FAIL: tload accepted a missing snapshot' >&2
  exit 1
fi
[[ $(cat "$TMP/error.out") == *999.json* ]]
printf 'n\n' | bash "$ROOT/bin/tmux-bin/tload" 1 2 3 > "$TMP/cancel.out"
[[ $(cat "$TMP/cancel.out") == *Cancelled.* ]]
[[ $(tmux display-message -p -t '=1:' '#{session_id}') == "$id_1" ]]
[[ $(tmux display-message -p -t '=3:' '#{session_id}') == "$id_3" ]]
[[ $(tmux display-message -p -t '=999:' '#{session_id}') == "$id_999" ]]
[[ $(tmux display-message -p -t '=1:1' '#{window_name}') == dirty-1 ]]
[[ $(tmux display-message -p -t '=3:1' '#{window_name}') == dirty-3 ]]
if tmux has-session -t '=2' 2> /dev/null; then
  echo 'FAIL: tload created a session before confirmation' >&2
  exit 1
fi

# Replacing the invoking session first must not interrupt the remaining restores.
tmux send-keys -t '=1:1' -l "bash '$ROOT/bin/tmux-bin/tload' 1 2 3 -y > '$TMP/batch.out' 2>&1"
tmux send-keys -t '=1:1' Enter
for ((attempt = 0; attempt < 100; attempt++)); do
  [[ $(tmux display-message -p -t '=3:1' '#{window_name}') == saved-3 ]] && break
  sleep 0.05
done
if ((attempt == 100)); then
  cat "$TMP/batch.out" "$TMP/.local/state/tmux/sessions/restore.log" >&2
  exit 1
fi
for session in 1 2 3; do
  [[ $(tmux display-message -p -t "=$session:1" '#{window_name}') == "saved-$session" ]]
done
[[ $(tmux display-message -p -t '=1:' '#{session_id}') != "$id_1" ]]
[[ $(tmux display-message -p -t '=3:' '#{session_id}') != "$id_3" ]]
[[ $(option 2 @color_variant) == violet ]]

# No arguments still restore the invoking current session.
current_id=$(tmux display-message -p -t current '#{session_id}')
tmux send-keys -t current:1 -l "bash '$ROOT/bin/tmux-bin/tload' -y > '$TMP/current-restore.out' 2>&1"
tmux send-keys -t current:1 Enter
for ((attempt = 0; attempt < 100; attempt++)); do
  [[ $(tmux display-message -p -t current '#{session_id}') == "$current_id" ]] || break
  sleep 0.05
done
[[ $(tmux display-message -p -t current '#{session_id}') != "$current_id" ]]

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

# Exercise the actual configured hooks, without sourcing unrelated user config.
for session in 1 2 3 999; do
  tmux kill-session -t "=$session"
done
tmux set-option -g @dotfiles_root "$ROOT"
awk '/^set-hook -g session-created /,/^# Use terminal-native/ {
  if ($0 !~ /^# Use terminal-native/) print
}' "$ROOT/home/.tmux.conf" > "$TMP/hooks.conf"
tmux source-file "$TMP/hooks.conf"
# tmux clients may return before their hooks finish. Mark the end of the hook
# queue so each ordinary create/close finishes before the next test operation.
tmux set-hook -ag session-created "run-shell 'touch $TMP/hook-done'"
tmux set-hook -ag session-closed "run-shell 'touch $TMP/hook-done'"
normal_change() {
  rm -f "$TMP/hook-done"
  tmux "$@"
  for ((attempt = 0; attempt < 100; attempt++)); do
    [[ -f $TMP/hook-done ]] && return
    sleep 0.05
  done
  echo 'FAIL: session hook did not finish' >&2
  return 1
}

# Normal creation and closure still compact numeric names.
normal_change new-session -d -s 8 -n untouched-0
[[ $(tmux display-message -p -t '=0:1' '#{window_name}') == untouched-0 ]]
for session in 1 2 3; do
  normal_change new-session -d -s "$session" -n "dirty-$session"
done
normal_change kill-session -t '=2'
[[ $(tmux display-message -p -t '=2:1' '#{window_name}') == dirty-3 ]]
# Renaming does not run the hooks: leave a deliberate numeric gap.
tmux rename-session -t '=2' 3
untouched_id=$(tmux display-message -p -t '=0:' '#{session_id}')
third_id=$(tmux display-message -p -t '=3:' '#{session_id}')

# An existing target must not shift either neighbor while it is replaced.
python3 "$ROOT/bin/tmux-bin/tmux-session" apply 1
[[ $(tmux display-message -p -t '=1:1' '#{window_name}') == saved-1 ]]
[[ $(tmux display-message -p -t '=3:' '#{session_id}') == "$third_id" ]]
if tmux has-session -t '=2' 2> /dev/null; then
  echo 'FAIL: restore compacted a numeric gap' >&2
  exit 1
fi

# Historical backups also restore a missing numeric target under the same hooks.
printf '1\n' | bash "$ROOT/bin/tmux-bin/tload" -b -y 2 > "$TMP/backup.out"
for ((attempt = 0; attempt < 100; attempt++)); do
  if tmux has-session -t '=2' 2> /dev/null; then
    restored_id=$(tmux display-message -p -t '=2:' '#{session_id}')
    [[ -z $(tmux show-options -t "$restored_id" renumber-windows) ]] && break
  fi
  sleep 0.05
done
((attempt < 100))
[[ $(tmux display-message -p -t '=2:1' '#{window_name}') == saved-2 ]]
[[ $(tmux display-message -p -t '=3:' '#{session_id}') == "$third_id" ]]

# Restore several distinct snapshots, including a missing target, in one worker.
normal_change kill-session -t '=2'
tmux rename-session -t '=2' 3
tmux rename-window -t '=1:1' dirty-1
python3 "$ROOT/bin/tmux-bin/tmux-session" apply 1 2 3
for session in 1 2 3; do
  [[ $(tmux display-message -p -t "=$session:1" '#{window_name}') == "saved-$session" ]]
done
[[ $(tmux display-message -p -t '=0:' '#{session_id}') == "$untouched_id" ]]
[[ $(tmux display-message -p -t '=0:1' '#{window_name}') == untouched-0 ]]
[[ $(tmux list-sessions -F '#{session_name}' | sort) == $'0\n1\n2\n3\ncolored\ncurrent\nplain' ]]
# Hook suppression must not persist after the restore worker exits.
normal_change new-session -d -s 9 -n normal-create
[[ $(tmux display-message -p -t '=4:1' '#{window_name}') == normal-create ]]
normal_change kill-session -t '=1'
[[ $(tmux display-message -p -t '=1:1' '#{window_name}') == saved-2 ]]
[[ $(tmux display-message -p -t '=3:1' '#{window_name}') == normal-create ]]

# Reproduce the reported context: zsh in session 0, whose window indexes 1/2
# conflict with session names 1/2. Every pane has a distinct name and directory.
# Restart only our private server for the complete numeric-session scenario.
tmux kill-server
SOCKET="$TMP/numeric"
printf '#!/bin/sh\nexec %s -S %s "$@"\n' "$TMUX_BIN" "$SOCKET" > "$TMP/bin/tmux"
ZSH=$(command -v zsh)
printf 'set -g default-shell "%s"\n' "$ZSH" >> "$TMP/tmux.conf"
tmux -f "$TMP/tmux.conf" new-session -d -s 0 -n saved-0-a
# Use the real session-renumber and lazy-activation hooks throughout this case.
tmux set-option -g @dotfiles_root "$ROOT"
tmux source-file "$TMP/hooks.conf"
awk '/^set-hook -g after-select-window /,/^}/' "$ROOT/home/.tmux.conf" > "$TMP/activate.conf"
tmux source-file "$TMP/activate.conf"
tmux set-hook -ag session-created "run-shell 'touch $TMP/hook-done'"
tmux set-hook -ag session-closed "run-shell 'touch $TMP/hook-done'"
for session in 1 2 3; do
  normal_change new-session -d -s "$session" -n "saved-$session-a"
done
for session in 0 1 2 3; do
  for pane in a b c; do
    mkdir -p "$TMP/cwd-$session-$pane"
  done
  tmux respawn-pane -k -t "=$session:1.1" -c "$TMP/cwd-$session-a" "$ZSH -f"
  tmux split-window -d -h -t "=$session:1" -c "$TMP/cwd-$session-b" "$ZSH -f"
  tmux new-window -d -t "=$session:2" -n "saved-$session-c" -c "$TMP/cwd-$session-c" "$ZSH -f"
  tmux select-pane -t "=$session:1.2"
done

# Run the public wrappers in the actual zsh pane, including its TMUX_PANE.
from_zero() {
  rm -f "$TMP/from-zero.done"
  tmux send-keys -t '=0:1.1' -l "$* > '$TMP/from-zero.out' 2>&1; echo \$? > '$TMP/from-zero.done'"
  tmux send-keys -t '=0:1.1' Enter
  for ((attempt = 0; attempt < 200; attempt++)); do
    if [[ -f $TMP/from-zero.done ]]; then
      [[ $(cat "$TMP/from-zero.done") == 0 ]] && return
      cat "$TMP/from-zero.out" >&2
      return 1
    fi
    sleep 0.05
  done
  echo 'FAIL: command in session 0 did not finish' >&2
  return 1
}
wait_restored() {
  local target=$1 expected=$2
  for ((attempt = 0; attempt < 200; attempt++)); do
    if tmux has-session -t "=$target" 2> /dev/null; then
      restored_id=$(tmux display-message -p -t "=$target:" '#{session_id}')
      if [[ $(tmux display-message -p -t "=$target:1" '#{window_name}') == "$expected" &&
            -z $(tmux show-options -t "$restored_id" renumber-windows) ]]; then
        return
      fi
    fi
    sleep 0.05
  done
  cat "$TMP/from-zero.out" "$TMP/.local/state/tmux/sessions/restore.log" >&2
  echo "FAIL: restore did not finish for $target" >&2
  return 1
}
check_numeric() {
  local target=$1 first_name=$2
  [[ $(tmux list-windows -t "=$target" -F '#{window_index}:#{window_name}') == "1:$first_name"$'\n'"2:saved-$target-c" ]]
  [[ $(tmux list-panes -t "=$target:1" -F '#{pane_index}:#{pane_current_path}:#{pane_active}') == "1:$TMP/cwd-$target-a:0"$'\n'"2:$TMP/cwd-$target-b:1" ]]
  [[ $(tmux display-message -p -t "=$target:2.1" '#{pane_current_path}') == "$TMP/cwd-$target-c" ]]
}
# A numeric set-option target must not clear the invoking session's override.
tmux set-option -t '=0:' renumber-windows off
from_zero "bash '$ROOT/bin/tmux-bin/tsave' 0 1 2 3"
for session in 0 1 2 3; do
  snapshot="$TMP/.local/state/tmux/sessions/$session.json"
  [[ $(jq -r '.windows[].name' "$snapshot") == "saved-$session-a"$'\n'"saved-$session-c" ]]
  [[ $(jq -r '.windows[].panes[].cwd' "$snapshot") == "$TMP/cwd-$session-a"$'\n'"$TMP/cwd-$session-b"$'\n'"$TMP/cwd-$session-c" ]]
done
zero_id=$(tmux display-message -p -t '=0:' '#{session_id}')
# The historical selection must differ from the latest snapshot, not just
# exercise the backup argument using an identical copy of the current JSON.
tmux rename-window -t '=1:1' latest-1-a
from_zero "bash '$ROOT/bin/tmux-bin/tsave' 1"
tmux rename-window -t '=1:1' dirty-1
from_zero "bash '$ROOT/bin/tmux-bin/tload' -y 1"
wait_restored 1 latest-1-a
check_numeric 1 latest-1-a
from_zero "printf '2\\n' | bash '$ROOT/bin/tmux-bin/tload' -b -y 1"
wait_restored 1 saved-1-a
check_numeric 1 saved-1-a
# Missing target plus a numeric gap, under the actual renumber hooks.
normal_change kill-session -t '=2'
tmux rename-session -t '=2' 3
tmux rename-window -t '=1:1' dirty-1
tmux rename-window -t '=3:1' dirty-3
from_zero "bash '$ROOT/bin/tmux-bin/tload' -y 1 2 3"
wait_restored 3 saved-3-a
check_numeric 1 latest-1-a
check_numeric 2 saved-2-a
check_numeric 3 saved-3-a
[[ $(tmux display-message -p -t '=0:' '#{session_id}') == "$zero_id" ]]
[[ $(tmux show-options -t '=0:' renumber-windows) == 'renumber-windows off' ]]
check_numeric 0 saved-0-a

# Selecting an unloaded window invokes the real activation hook. Cwd and pane
# selection must survive both explicit activation and hook-driven activation.
for session in 1 2 3; do
  tmux select-window -t "=$session:2"
  for ((attempt = 0; attempt < 200; attempt++)); do
    [[ -z $(tmux show-options -wqv -t "=$session:2" @tload_pending) ]] && break
    sleep 0.05
  done
  ((attempt < 200))
  [[ $(tmux display-message -p -t "=$session:2.1" '#{pane_current_command}') == zsh ]]
  check_numeric "$session" "$([[ $session == 1 ]] && echo latest-1-a || echo saved-$session-a)"
done
# No-argument commands must use the invoking pane even with another session
# most recently created/used. Exercise a real shell, not only run-shell context.
tmux send-keys -t '=0:1.1' -l "bash '$ROOT/bin/tmux-bin/tsave' > '$TMP/implicit-save.out' 2>&1; touch '$TMP/implicit-save-done'"
tmux send-keys -t '=0:1.1' Enter
for ((attempt = 0; attempt < 200; attempt++)); do
  [[ -f $TMP/implicit-save-done ]] && break
  sleep 0.05
done
((attempt < 200))
[[ $(cat "$TMP/implicit-save.out") == *'Saved session 0:'* ]]
tmux send-keys -t '=0:1.1' -l "bash '$ROOT/bin/tmux-bin/tload' -y > '$TMP/implicit-load.out' 2>&1"
tmux send-keys -t '=0:1.1' Enter
for ((attempt = 0; attempt < 200; attempt++)); do
  [[ $(tmux display-message -p -t '=0:' '#{session_id}') != "$zero_id" ]] && break
  sleep 0.05
done
((attempt < 200))
wait_restored 0 saved-0-a
check_numeric 0 saved-0-a
[[ $(tmux list-sessions -F '#{session_name}' | sort) == $'0\n1\n2\n3' ]]
[[ ! -s $TMP/.local/state/tmux/sessions/restore.log ]]

echo 'PASS: tsave/tload preserve names, cwd, panes, colors, borders, numeric targets, and history from session 0 with real hooks'
