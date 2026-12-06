#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
TMP=$(mktemp -d)
SOCKET="$TMP/s"
trap 'tmux -S "$SOCKET" kill-server 2> /dev/null || true; rm -rf "$TMP"' EXIT
fail() {
  echo "FAIL: $*" >&2
  exit 1
}

# Route every tmux call, including those from the scripts, to a private server
# that loads the real configuration through the installed symlink.
mkdir "$TMP/bin"
printf '#!/bin/sh\nexec %s -S %s "$@"\n' "$(command -v tmux)" "$SOCKET" > "$TMP/bin/tmux"
chmod +x "$TMP/bin/tmux"
export PATH="$TMP/bin:$PATH" HOME="$TMP"
unset TMUX
ln -s "$ROOT/home/.tmux.conf" "$TMP/.tmux.conf"
tmux -f "$TMP/.tmux.conf" new-session -d -s test -x 120 -y 20 -n alpha
tmux new-window -d -t test: -n beta
tmux new-window -d -t test: -n gamma
session=$(tmux display-message -p -t test '#{session_id}')
mark() { tmux set-option -w -t "test:$1" @agent_status "$2" \; set-option -w -t "test:$1" @agent_attention "$3"; }
status_of() { tmux show-options -wqv -t "test:$1" @agent_status; }
render() { bash "$ROOT/bin/tmux-bin/tmux-status-windows" 0 "$session" 120; }
selected=$(tmux show-options -gqv @color_selected)
[[ -n $selected ]] || fail 'no selection color'

# A window whose agent needs the user is drawn on the selection color, bold; the label
# and therefore the wrapping stay unchanged.
before=$(render)
mark 2 'done' 1
row=$(render)
[[ $row == *",bg=$selected,bold] 2:beta "* ]] || fail "attention: $row"
others=${row/",bg=$selected,"/}
[[ $others != *"bg=$selected,"* ]] || fail "others: $row"
tmux set-option -wu -t test:2 @agent_attention
[[ $(render) == "$before" ]] || fail 'attention kept after unset'

# The active window keeps its background and shows attention as underlined
# text; the underline ends with the entry.
active_bg=$(tmux show-options -gqv @color_active)
mark 1 'done' 1
row=$(render)
[[ $row == *"#[fg=$selected,bg=$active_bg,bold,underscore] 1:alpha #[nounderscore]"* ]] || fail "active attention: $row"
tmux set-option -wu -t test:1 @agent_attention

# agent-config runs @agent_status_hook after each change: it must re-sync the rows.
hook=$(tmux show-options -gqv @agent_status_hook)
[[ $hook == *'/bin/tmux-bin/tmux-status-windows --sync' ]] || fail "hook: $hook"
tmux run-shell "$hook" || fail 'hook failed'

# Busy labels reserve the same two columns in row counting and rendering.
[[ $(bash "$ROOT/bin/tmux-bin/tmux-status-windows" --rows "$session" 62) == 1 ]] || fail 'idle wrapping'
mark 2 working ''
row=$(render)
tmux set-option -t "$session" @tmux_window_row0 "$row"
frame() { tmux display-message -p -t "$session" '#{E:@tmux_window_row0}'; }
first=$(frame)
[[ $first =~ 2:beta\ [⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏]\  ]] || fail "busy spinner: $first"
[[ $first == *' 1:alpha '* && $first == *' 3:gamma '* ]] || fail "labels: $first"
# Advancing the shared frame changes the cached row without rerendering.
frames=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏)
for index in "${!frames[@]}"; do
  tmux set-option -g @tmux_spinner_frame "$index"
  [[ $(frame) == *"2:beta ${frames[$index]} "* ]] || fail "cycle frame $index"
done
[[ $(bash "$ROOT/bin/tmux-bin/tmux-status-windows" --rows "$session" 62) == 2 ]] || fail 'busy wrapping'
[[ $(bash "$ROOT/bin/tmux-bin/tmux-status-windows" 1 "$session" 62) == *' 3:gamma '* ]] || fail 'busy overflow row'
# The active window animates too, including when attention is retained.
mark 1 working 1
[[ $(render) == *"#[fg=$selected,bg=$active_bg,bold,underscore] 1:alpha #{"* ]] || fail 'active busy attention'
for state in waiting 'done' stale idle; do
  mark 1 "$state" ''
  mark 2 "$state" ''
  [[ $(render) == "$before" ]] || fail "spinner kept for $state"
done
tmux set-option -wu -t test:1 @agent_status
tmux set-option -wu -t test:2 @agent_status
[[ $(render) == "$before" ]] || fail 'spinner kept after clear'
[[ $(tmux show-options -gqv status-interval) == 1 ]] || fail 'animation refresh interval'

# Selecting a window acknowledges its notification, whatever the state, and
# only there; the detailed state stays.
mark 2 'done' 1
mark 3 waiting 1
tmux select-window -t test:2
sleep 0.3
[[ -z $(tmux show-options -wqv -t test:2 @agent_attention) && $(status_of 2) == 'done' ]] || fail 'done not acknowledged'
[[ $(tmux show-options -wqv -t test:3 @agent_attention) == 1 ]] || fail 'other window cleared'
tmux select-window -t test:3
sleep 0.3
[[ -z $(tmux show-options -wqv -t test:3 @agent_attention) && $(status_of 3) == waiting ]] || fail 'waiting not acknowledged'

# Observe actual status bytes on two attached PTYs, not just format expansion.
# Reloading the config must not multiply the timer; detached/idle sessions stop.
python3 - "$ROOT" <<'PYTEST'
import codecs
import fcntl
import os
import pty
import re
import select
import statistics
import struct
import subprocess
import sys
import termios
import time

root = sys.argv[1]
frames = "⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏"
# Unicode braille bits: left column 1,2,3; right column 4,5,6.
# The trail turns clockwise around all six positions, including the wrap.
dots = [(1, 2, 4), (1, 4, 5), (1, 4, 5, 6), (4, 5, 6),
        (3, 4, 5, 6), (3, 5, 6), (2, 3, 6), (1, 2, 3, 6),
        (1, 2, 3), (1, 2, 3, 4)]
assert [ord(g) - 0x2800 for g in frames] == [
    sum(1 << (d - 1) for d in positions) for positions in dots]

def tm(*args):
    return subprocess.check_output(["tmux", *args], text=True).strip()

def sync():
    tm("run-shell", tm("show-options", "-gqv", "@agent_status_hook"))

clients = []
try:
    tm("set-option", "-w", "-t", "test:2", "@agent_status", "working")
    for _ in range(2):
        master, slave = pty.openpty()
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 120, 0, 0))
        client = subprocess.Popen(["tmux", "attach-session", "-t", "test"],
                                  stdin=slave, stdout=slave, stderr=slave,
                                  env=dict(os.environ, TERM="xterm-256color"))
        os.close(slave)
        clients.append((master, client))
    sync()
    tm("source-file", root + "/home/.tmux.conf")
    # Drain startup/reload redraws before timing steady-state frame changes.
    def observe(seconds):
        events = {fd: [] for fd, _ in clients}
        decoders = {fd: codecs.getincrementaldecoder("utf-8")("replace") for fd in events}
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            ready, _, _ = select.select(list(events), [], [], max(0, end - time.monotonic()))
            for fd in ready:
                text = decoders[fd].decode(os.read(fd, 65536))
                for glyph in re.findall("[" + frames + "]", text):
                    if not events[fd] or glyph != events[fd][-1][1]:
                        events[fd].append((time.monotonic(), glyph))
        return events

    observe(0.6)
    for events in observe(2.8).values():
        assert len(events) >= 18, ("missing subsecond frames", events)
        assert set(g for _, g in events) == set(frames), events
        for (_, previous), (_, current) in zip(events, events[1:]):
            assert current == frames[(frames.index(previous) + 1) % 10], events
        gaps = [b[0] - a[0] for a, b in zip(events, events[1:])]
        assert 0.100 <= statistics.median(gaps) <= 0.150, gaps
        assert max(gaps) < 0.300, gaps
        print(f"PTY cycle: {len(events)} frames; spacing min/median/max "
              f"{min(gaps)*1000:.1f}/{statistics.median(gaps)*1000:.1f}/{max(gaps)*1000:.1f} ms")
    tm("set-option", "-w", "-t", "test:2", "@agent_status", "idle")
    sync()
    observe(0.2)
    stopped = tm("show-options", "-gqv", "@tmux_spinner_frame")
    assert not any(observe(0.4).values()), "idle spinner output"
    assert tm("show-options", "-gqv", "@tmux_spinner_frame") == stopped, "idle timer advanced"
    tm("detach-client", "-s", "test")
    for _, client in clients:
        client.wait(timeout=3)
    tm("set-option", "-w", "-t", "test:2", "@agent_status", "working")
    stopped = tm("show-options", "-gqv", "@tmux_spinner_frame")
    time.sleep(0.3)
    assert tm("show-options", "-gqv", "@tmux_spinner_frame") == stopped, "detached timer advanced"
finally:
    for fd, client in clients:
        if client.poll() is None:
            client.terminate()
            client.wait(timeout=3)
        os.close(fd)
PYTEST

echo 'PASS: tmux agent status'
