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
mkdir -p "$TMP/bin" "$TMP/.local/bin"
printf '#!/bin/sh\nexec %s -S %s "$@"\n' "$(command -v tmux)" "$SOCKET" > "$TMP/bin/tmux"
cat > "$TMP/bin/agent-task" <<'FIXTURE'
#!/bin/sh
if [ "$#" -eq 1 ] && [ "$1" = actions ]; then
  printf '%s\n' "$*" >> "$HOME/action-invocations"
  printf 'ACTION POPUP FIXTURE\n'
  exec sleep 120
fi
exit 2
FIXTURE
# The installed status command must work without its directory on tmux's PATH.
cat > "$TMP/.local/bin/agent-task" <<'FIXTURE'
#!/bin/sh
[ "$#" -eq 1 ] && [ "$1" = actions-status ] || exit 2
value=$(cat "$HOME/action-count")
case "$value" in
  0) ;;
  error) printf '%s\n' '{"error":"fixture source failed"}'; exit 1 ;;
  *) printf '● %s\n' "$value" ;;
esac
FIXTURE
printf '2\n' > "$TMP/action-count"
chmod +x "$TMP/bin/tmux" "$TMP/bin/agent-task" "$TMP/.local/bin/agent-task"
export PATH="$TMP/bin:$PATH" HOME="$TMP"
[[ :$PATH: != *":$HOME/.local/bin:"* ]] || fail 'installed fixture directory is on PATH'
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
[[ $first == *'2:beta | '* ]] || fail "busy spinner: $first"
[[ $first == *' 1:alpha '* && $first == *' 3:gamma '* ]] || fail "labels: $first"
# Advancing the shared frame changes the cached row without rerendering.
frames=('|' '/' '-' '\')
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
frames = "|/-\\"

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
    # Drain startup/reload redraws before timing steady-state frame changes.
    def observe(seconds):
        events = {fd: [] for fd, _ in clients}
        decoders = {fd: codecs.getincrementaldecoder("utf-8")("replace") for fd in events}
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            ready, _, _ = select.select(list(events), [], [], max(0, end - time.monotonic()))
            for fd in ready:
                text = decoders[fd].decode(os.read(fd, 65536))
                text = re.sub(r"\x1b\[[0-?]*[ -/]*[@-~]", "", text)
                # Match the busy label to exclude slashes in dates and pane paths.
                for glyph in re.findall("2:beta ([" + re.escape(frames) + "]) ", text):
                    if not events[fd] or glyph != events[fd][-1][1]:
                        events[fd].append((time.monotonic(), glyph))
        return events

    def reload():
        subprocess.run(["bash", root + "/bin/tmux-bin/treload"], check=True)

    def check_cycle(label):
        observe(0.4)
        for events in observe(2.0).values():
            check_events(label, events)

    def check_events(label, events):
        assert 12 <= len(events) <= 19, ("unexpected frame count", label, len(events))
        assert set(g for _, g in events) == set(frames), events
        for (_, previous), (_, current) in zip(events, events[1:]):
            assert current == frames[(frames.index(previous) + 1) % len(frames)], events
        gaps = [b[0] - a[0] for a, b in zip(events, events[1:])]
        assert 0.100 <= statistics.median(gaps) <= 0.150, gaps
        assert max(gaps) < 0.300, gaps
        print(f"PTY {label}: {len(events)} frames; spacing min/median/max "
              f"{min(gaps)*1000:.1f}/{statistics.median(gaps)*1000:.1f}/{max(gaps)*1000:.1f} ms")
    check_cycle("config startup")
    # Let an already-scheduled callback run with recursion disabled, leaving
    # the old started flag set, as on a server whose spinner has stopped.
    tick = tm("show-options", "-gqv", "@tmux_spinner_tick")
    step = tm("show-options", "-gqv", "@tmux_spinner_step")
    tm("set-option", "-g", "@tmux_spinner_step", "")
    tm("set-option", "-g", "@tmux_spinner_tick", "")
    time.sleep(0.4)
    tm("set-option", "-g", "@tmux_spinner_tick", tick)
    tm("set-option", "-g", "@tmux_spinner_step", step)
    observe(0.2)
    stopped = tm("show-options", "-gqv", "@tmux_spinner_frame")
    assert not any(observe(0.3).values()), "spinner did not stop for recovery test"
    assert tm("show-options", "-gqv", "@tmux_spinner_frame") == stopped
    reload()
    check_cycle("stopped recovery")
    for _ in range(5):
        reload()
    tm("run-shell", "-b", "-C", "#{@tmux_spinner_tick}")
    tm("run-shell", "-b", "-C", "#{@tmux_spinner_tick}")
    check_cycle("repeated reload and start")
    # Model an old-config callback already captured by run-shell before reload.
    # It advances once and invokes the current entry point after its delay.
    tm("run-shell", "-b", "-C", "-d", "0.1",
       "set-option -gF @tmux_spinner_frame '#{e|%:#{e|+:#{@tmux_spinner_frame},1},4}' ; "
       "run-shell -b -C -d 0.125 '#{@tmux_spinner_tick}'")
    reload()
    check_cycle("old callback during reload")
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

# A nested real tmux client is rendered by the outer pane's terminal emulator.
# Capture only its first screen row: pane output/history cannot satisfy checks.
python3 - <<'PYTEST'
import os
import re
import shlex
import subprocess
import time
from pathlib import Path


def tm(*args):
    return subprocess.check_output(["tmux", *args], text=True).rstrip("\n")


count = Path(os.environ["HOME"]) / "action-count"
tm("set-option", "-g", "default-terminal", "xterm-256color")
for width in (80, 120):
    count.write_text("1\n")
    tm("new-session", "-d", "-s", "dense", "-x", str(width), "-y", "24",
       "-n", "w001", "printf '● 999999 pane history decoy\n'; exec sleep 120")
    for index in range(2, 15):
        tm("new-window", "-d", "-t", "dense:", "-n", f"w{index:03}", "sleep 120")
    # Clear TMUX only in the private pane, to attach to the private server.
    tm("new-session", "-d", "-s", "screen", "-x", str(width), "-y", "24",
       "env -u TMUX tmux attach-session -t dense")
    try:
        for value in ("1", "12345", "0", "error"):
            count.write_text(value + "\n")
            time.sleep(2.2)
            row = tm("capture-pane", "-p", "-t", "screen:1.1").splitlines()[0]
            date = re.search(r"\d{4}/\d{2}/\d{2} \((?:Mon|Tue|Wed|Thu|Fri|Sat|Sun)\) \d{2}:\d{2}", row)
            assert date, ("English date missing", width, value, row)
            label = "" if value == "0" else '{"error":"fixture source failed"}' if value == "error" else "● " + value
            expected = "[dense] " + (label + " " if label else "") + date.group()
            assert expected in row, ("status order and spacing", width, value, row)
            if value == "0":
                assert "●" not in row, (width, value, row)
            elif value == "error":
                assert '{"error":"fixture source failed"}' in row, (width, value, row)
            else:
                assert "● " + value in row, (width, value, row)
            styled = tm("capture-pane", "-pe", "-t", "screen:1.1").splitlines()[0]
            styles = [("[dense]", 38, "@color_white"), ("[dense]", 48, "@color_active"),
                      (date.group(), 38, "@color_white"), (date.group(), 48, "@color_active")]
            if label:
                styles += [(label, 38, "@color_accent"), (label, 48, "@color_active")]
            for needle, channel, option in styles:
                color = tm("show-options", "-gqv", option).lstrip("#")
                rgb = tuple(str(int(color[i:i+2], 16)) for i in (0, 2, 4))
                codes = re.findall(r"\x1b\[" + str(channel) + r";2;(\d+);(\d+);(\d+)m", styled[:styled.index(needle)])
                assert codes and codes[-1] == rgb, (width, value, option, styled)
            assert "1:w001" in row, ("window list hidden", width, value, row)
            assert "999999" not in row, ("pane history mistaken for status", row)
            print(f"PASS: {width} columns, {value}: {row}")
        if width == 120:
            bindings = [shlex.split(line) for line in tm("list-keys", "-T", "prefix").splitlines()]
            binding = next(parts[4:] for parts in bindings if parts[3] == "A")
            assert binding == ["display-popup", "-E", "-h", "80%", "-w", "90%", "agent-task actions"], binding
            tm("send-keys", "-t", "screen:1.1", "C-t", "A")
            time.sleep(0.5)
            assert "ACTION POPUP FIXTURE" in tm("capture-pane", "-p", "-t", "screen:1.1"), "popup did not open"
            tm("send-keys", "-t", "screen:1.1", "C-c")
            time.sleep(0.5)
            assert "ACTION POPUP FIXTURE" not in tm("capture-pane", "-p", "-t", "screen:1.1"), "popup did not close"
            assert (count.parent / "action-invocations").read_text() == "actions\n", "unexpected popup invocation"
            print("PASS: Prefix+Shift-A opens public agent-task actions popup; Ctrl-C closes")
    finally:
        tm("kill-session", "-t", "screen")
        tm("kill-session", "-t", "dense")
PYTEST

echo 'PASS: tmux agent status'
