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
mkdir -p "$TMP/cockpit-workspace" "$TMP/origins"
export AGENT_CONFIG_OCP_ORIGINS="$TMP/origins" XDG_STATE_HOME="$TMP/state"
cat > "$TMP/bin/agent-task" <<'FIXTURE'
#!/bin/sh
if [ "$1" = action ]; then
  if [ -n "${TMUX_ACTION_TEST_CLI:-}" ]; then exec "$TMUX_ACTION_TEST_CLI" "$@"; fi
  request=$(cat)
  case "$request" in
    *'"op": "navigate"'*)
      printf '%s\n' "$request" >> "$HOME/navigation"
      echo 'Owner unavailable' >&2; exit 1 ;;
  esac
  echo '[{"id":"second","origin":"/second"},{"id":"first","origin":"/first"}]'
  exit 0
fi
[ "$1" = action-web ] && [ "$2" = --workspace ] && [ "$3" = "$HOME/cockpit-workspace" ] || exit 2
request=$(cat)
case "$request" in
  *'"op": "cleanup"'*)
    printf '%s\n' "$request" >> "$HOME/cleanups"
    echo '{"error":"Expected list or submit", "code":"invalid"}'; exit 1 ;;
  *'"op": "submit"'*)
    printf '%s\n' "$request" >> "$HOME/submissions"
    if [ -f "$HOME/reject-submit" ]; then
      echo '{"error":"Action changed; refresh", "code":"stale"}'; exit 1
    fi
    echo '{"ok":true}'
    exit 0 ;;
esac
[ "$request" = '{"op": "list"}' ] || exit 2
if [ -n "${TMUX_ACTION_TEST_CLI:-}" ]; then
  printf '%s\n' '{"op":"list"}' | "$TMUX_ACTION_TEST_CLI" "$@"
elif [ -f "$HOME/popup-items" ]; then
  python3 - <<'PYITEMS'
import json
from pathlib import Path
home = Path.home()
log = home / 'submissions'
sent = {json.loads(line)['id'] for line in log.read_text().splitlines()} if log.exists() else set()
items = json.loads((home / 'popup-items').read_text())
print(json.dumps({'items': [item for item in items if item['id'] not in sent]}))
PYITEMS
else
  case "$(cat "$HOME/action-count")" in
    error) echo 'actual CLI failure fixture' >&2; exit 1 ;;
    0) echo '{"items":[]}' ;;
    *) echo '{"items":[{"id":"first","revision":"snapshot-1","category":"decision","candidates":["Keep","Change"],"title":"ACTION POPUP FIXTURE","request":"Read the current request","owner":"Test"},{"id":"second","revision":"snapshot-2","category":"permission","reply":{"content":"Literal permitted reply"},"title":"SECOND ENTRY","request":"Second request detail","owner":"Test"},{"id":"third","revision":"snapshot-3","category":"merge","title":"MERGE ENTRY","request":"Merge detail","owner":"Test"},{"id":"fourth","revision":"snapshot-4","category":"manual","title":"MANUAL ENTRY","request":"Manual detail","owner":"Test"},{"id":"fifth","revision":"snapshot-5","category":"verification","title":"VERIFY ENTRY","request":"Verify detail","owner":"Test"}]}' ;;
  esac
fi
FIXTURE
# The installed status command must work without its directory on tmux's PATH.
cat > "$TMP/.local/bin/agent-task" <<'FIXTURE'
#!/bin/sh
if [ "$1" = action-web ] || [ "$1" = action ]; then
  exec "$HOME/bin/agent-task" "$@"
fi
[ "$#" -eq 1 ] && [ "$1" = actions-status ] || exit 2
[ "${AGENT_CONFIG_ACTIONS_WORKSPACES:-}" = "${EXPECTED_WORKSPACES:-$HOME/cockpit-workspace}" ] || exit 2
value=$(cat "$HOME/action-count")
printf '%s\n' "$value" > "$HOME/reading"
while [ -f "$HOME/hold" ]; do sleep 0.05; done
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
unset TMUX AGENT_CONFIG_ACTIONS_WORKSPACES EXPECTED_WORKSPACES
ln -s "${TMUX_ACTION_TEST_CONFIG:-$ROOT/home/.tmux.conf}" "$TMP/.tmux.conf"
# Supply a private palette even in a fresh checkout without generated files.
THEME_VARIANT=teal
source "$ROOT/theme/colors.sh"
for name in bg fg accent selected active inactive white prefix border_active; do
  variable="COLOR_$(printf '%s' "$name" | tr '[:lower:]' '[:upper:]')"
  printf "set -g @color_%s '%s'\n" "$name" "${!variable}"
done > "$TMP/test.conf"
printf 'source-file "%s"\n' "$TMP/.tmux.conf" >> "$TMP/test.conf"
tmux -f "$TMP/test.conf" new-session -d -s test -x 120 -y 20 -n alpha
tmux new-window -d -t test: -n beta
tmux new-window -d -t test: -n gamma
if [ "${TMUX_ACTION_POPUP_ONLY:-0}" != 1 ]; then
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
  tmux set-environment -gh TMUX_SPINNER_FRAME "$index"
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
    tm("new-session", "-d", "-s", "quiet", "sleep 120")
    tm("set-option", "-t", "quiet", "status-interval", "0")
    tm("set-option", "-t", "quiet", "status-format[0]", "QUIET-STATUS-#{TMUX_SPINNER_FRAME}")
    for session_name in ("test", "test", "quiet"):
        master, slave = pty.openpty()
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 32, 120, 0, 0))
        client = subprocess.Popen(["tmux", "attach-session", "-t", session_name],
                                  stdin=slave, stdout=slave, stderr=slave,
                                  env=dict(os.environ, TERM="xterm-256color"))
        os.close(slave)
        clients.append((master, client))
    busy_fds = [fd for fd, _ in clients[:2]]
    quiet_fd = clients[2][0]
    sync()
    # Populate the visible pane once; later copies in the PTY are retransmissions.
    tm("respawn-pane", "-k", "-t", "test:3",
       "seq -w 1 28 | sed 's/^/STATIC-PANE-LINE-/' ; exec sleep 120")
    # Drain startup/reload redraws before timing steady-state frame changes.
    def observe(seconds, output=None):
        events = {fd: [] for fd, _ in clients}
        decoders = {fd: codecs.getincrementaldecoder("utf-8")("replace") for fd in events}
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            ready, _, _ = select.select(list(events), [], [], max(0, end - time.monotonic()))
            for fd in ready:
                text = decoders[fd].decode(os.read(fd, 65536))
                text = re.sub(r"\x1b\[[0-?]*[ -/]*[@-~]", "", text)
                if output is not None:
                    output[fd] += text
                # Match the busy label to exclude slashes in dates and pane paths.
                for glyph in re.findall("2:beta ([" + re.escape(frames) + "]) ", text):
                    if not events[fd] or glyph != events[fd][-1][1]:
                        events[fd].append((time.monotonic(), glyph))
        return events

    def reload():
        subprocess.run(["bash", root + "/bin/tmux-bin/treload"], check=True)

    def check_cycle(label, check_redraw=False):
        observe(0.4)
        output = {fd: "" for fd, _ in clients}
        events = observe(2.0, output)
        for fd in busy_fds:
            check_events(label, events[fd])
            if check_redraw:
                lines = re.findall(r"STATIC-PANE-LINE-([0-9]{2})", output[fd])
                assert not lines, (label, len(lines), "pane lines resent", len(set(lines)), "distinct")
                print("PTY steady-state pane lines resent: 0")
        if check_redraw:
            assert "QUIET-STATUS-" not in output[quiet_fd], "idle session status refreshed"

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
    # Prove the line detector sees the pane on each attached terminal.
    initial = {fd: "" for fd, _ in clients}
    # An explicit redraw after resize makes all 28 markers visible to the probe.
    observe(0.4)
    for tty in tm("list-clients", "-F", "#{client_tty}").splitlines():
        tm("refresh-client", "-t", tty)
    observe(0.3, initial)
    assert all(len(set(re.findall(r"STATIC-PANE-LINE-([0-9]{2})", initial[fd]))) == 28 for fd in busy_fds)
    assert "QUIET-STATUS-" in initial[quiet_fd], "idle session status probe missing"
    check_cycle("config startup", check_redraw=True)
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
    stopped = tm("display-message", "-p", "#{TMUX_SPINNER_FRAME}")
    # Badge color changes may redraw the same stopped spinner glyph.
    assert all(glyph == frames[int(stopped)]
               for events in observe(0.3).values() for _, glyph in events), "spinner did not stop for recovery test"
    assert tm("display-message", "-p", "#{TMUX_SPINNER_FRAME}") == stopped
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
    stopped = tm("display-message", "-p", "#{TMUX_SPINNER_FRAME}")
    assert not any(observe(0.4).values()), "idle spinner output"
    assert tm("display-message", "-p", "#{TMUX_SPINNER_FRAME}") == stopped, "idle timer advanced"
    tm("detach-client", "-s", "test")
    for _, client in clients[:2]:
        client.wait(timeout=3)
    tm("set-option", "-w", "-t", "test:2", "@agent_status", "working")
    stopped = tm("display-message", "-p", "#{TMUX_SPINNER_FRAME}")
    time.sleep(0.3)
    assert tm("display-message", "-p", "#{TMUX_SPINNER_FRAME}") == stopped, "detached timer advanced"
finally:
    for fd, client in clients:
        if client.poll() is None:
            client.terminate()
            client.wait(timeout=3)
        os.close(fd)
PYTEST

fi

# A nested real tmux client is rendered by the outer pane's terminal emulator.
# Capture only its first screen row: pane output/history cannot satisfy checks.
ROOT="$ROOT" python3 - <<'PYTEST'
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
for width in ((120,) if os.environ.get("TMUX_ACTION_POPUP_ONLY") == "1" else (80, 120)):
    if width == 120:
        workspaces = f"{count.parent}/first workspace:{count.parent}/second"
        tm("set-environment", "-g", "AGENT_CONFIG_ACTIONS_WORKSPACES", workspaces)
        tm("set-environment", "-g", "EXPECTED_WORKSPACES", workspaces)
    count.write_text("1\n")
    tm("new-session", "-d", "-s", "dense", "-x", str(width), "-y", "24",
       "-n", "w001", "printf '● 999999 pane history decoy\n'; exec sleep 120")
    for index in range(2, 15):
        tm("new-window", "-d", "-t", "dense:", "-n", f"w{index:03}", "sleep 120")
    # Clear TMUX only in the private pane, to attach to the private server.
    tm("new-session", "-d", "-s", "screen", "-x", str(width), "-y", "24",
       "env -u TMUX tmux attach-session -t dense")
    try:
        for value in (() if os.environ.get("TMUX_ACTION_POPUP_ONLY") == "1" else ("2", "12345", "error", "0")):
            if value == "12345":
                # A slow read across treload must not blank the retained badge or clock.
                hold = count.parent / "hold"
                hold.touch()
                count.write_text("12345\n")
                try:
                    subprocess.run([os.environ["ROOT"] + "/bin/tmux-bin/treload"], check=True)
                    for _ in range(32):
                        time.sleep(0.05)
                        row = tm("capture-pane", "-p", "-t", "screen:1.1").splitlines()[0]
                        assert re.search(r" !2  \[dense\] \d{4}/\d{2}/\d{2} \(\w+\) \d{2}:\d{2}", row), row
                    assert (count.parent / "reading").read_text().strip() == value
                finally:
                    hold.unlink()
            else:
                count.write_text(value + "\n")
            time.sleep(2.2)
            row = tm("capture-pane", "-p", "-t", "screen:1.1").splitlines()[0]
            date = re.search(r"\d{4}/\d{2}/\d{2} \((?:Mon|Tue|Wed|Thu|Fri|Sat|Sun)\) \d{2}:\d{2}", row)
            assert date, ("English date missing", width, value, row)
            label = "" if value == "0" else "!12345" if value == "error" else "!" + value
            expected = (" " + label + "  " if label else "") + "[dense] " + date.group()
            assert expected in row, ("status order and spacing", width, value, row)
            if value == "0":
                assert "●" not in row and "!" not in row, (width, value, row)
            elif value == "error":
                assert (count.parent / "reading").read_text().strip() == "error"
                assert "error" not in row, (width, value, row)
            else:
                assert "!" + value in row and "! " not in row, (width, value, row)
            styled = tm("capture-pane", "-pe", "-t", "screen:1.1").splitlines()[0]
            styles = [("[dense]", 38, "@color_white"), ("[dense]", 48, "@color_active"),
                      (date.group(), 38, "@color_white"), (date.group(), 48, "@color_active")]
            for needle, channel, option in styles:
                color = tm("show-options", "-gqv", option).lstrip("#")
                rgb = tuple(str(int(color[i:i+2], 16)) for i in (0, 2, 4))
                codes = re.findall(r"\x1b\[" + str(channel) + r";2;(\d+);(\d+);(\d+)m", styled[:styled.index(needle)])
                assert codes and codes[-1] == rgb, (width, value, option, styled)
            if value == "0":
                prefix = styled[:styled.index("[dense]")]
                assert prefix.endswith(" ") and not prefix.endswith("  "), ("zero session margin", styled)
            # Force each second of the three-second cycle through the real renderer.
            if value == "2":
                original = tm("show-options", "-gqv", "status-right")
                for second, color in enumerate(("#af5f00", "#af5f00", "#ffaf00")):
                    tm("set-option", "-g", "status-right", original.replace("%s", str(second)))
                    tm("refresh-client", "-S")
                    time.sleep(0.2)
                    pulse = tm("capture-pane", "-pe", "-t", "screen:1.1").splitlines()[0]
                    prefix = pulse[:pulse.index("!2")]
                    assert prefix.endswith(" ") and not prefix.endswith("  "), ("left badge padding", pulse)
                    codes = re.findall(r"\x1b\[48;2;(\d+);(\d+);(\d+)m", prefix)
                    rgb = tuple(str(int(color[i:i+2], 16)) for i in (1, 3, 5))
                    assert codes and codes[-1] == rgb, (width, second, pulse)
                    # The base background must switch to badge color without an outer space.
                    badge_start = prefix.rindex("\x1b[48;2;" + ";".join(rgb) + "m")
                    backgrounds = re.findall(r"\x1b\[48;2;(\d+);(\d+);(\d+)m", prefix[:badge_start])
                    assert backgrounds[-1] != ("57", "57", "57"), ("outer badge margin", pulse)
                    foregrounds = re.findall(r"\x1b\[38;2;(\d+);(\d+);(\d+)m", prefix)
                    assert foregrounds[-1] == (("0", "0", "0") if second == 2 else ("255", "255", "255")), pulse
                    # Both base colors must be restored before the one separator.
                    suffix = pulse[pulse.index("!2") + 2:pulse.index("[dense]")]
                    assert suffix.startswith(" \x1b"), ("right badge padding", pulse)
                    reset, separator = suffix[1:].split(" ", 1)
                    assert separator == "", ("badge separator", pulse)
                    for channel, option in ((38, "@color_white"), (48, "@color_active")):
                        base = tm("show-options", "-gqv", option).lstrip("#")
                        rgb = tuple(str(int(base[i:i+2], 16)) for i in (0, 2, 4))
                        codes = re.findall(r"\x1b\[" + str(channel) + r";2;(\d+);(\d+);(\d+)m",
                                           prefix + "!2" + reset)
                        assert codes and codes[-1] == rgb, ("badge color reset", channel, pulse)
                    plain = re.sub(r"\x1b\[[0-?]*[ -/]*[@-~]", "", pulse)
                    assert expected in plain and len(plain) <= width, (width, second, plain)
                tm("set-option", "-g", "status-right", original)
                if width == 120:
                    # Also observe a full live cycle without forcing redraws.
                    colors = set()
                    end = time.monotonic() + 3.3
                    while time.monotonic() < end:
                        time.sleep(0.2)
                        live = tm("capture-pane", "-pe", "-t", "screen:1.1").splitlines()[0]
                        codes = re.findall(r"\x1b\[48;2;(\d+);(\d+);(\d+)m", live[:live.index("!2")])
                        colors.add(codes[-1])
                    assert colors == {("175", "95", "0"), ("255", "175", "0")}, colors
            assert len(row) <= width, (width, value, row)
            assert "1:w001" in row, ("window list hidden", width, value, row)
            assert "999999" not in row, ("pane history mistaken for status", row)
            print(f"PASS: {width} columns, {value}: {row}")
        if width == 120:
            bindings = [shlex.split(line) for line in tm("list-keys", "-T", "prefix").splitlines()]
            binding = next(parts[4:] for parts in bindings if parts[3] == "a")
            binding[-1] = binding[-1].replace(r"\$", "$")
            real_cli = os.environ.get("TMUX_ACTION_TEST_CLI")
            if real_cli:
                # Retain the actual removed command as a negative control.
                old = subprocess.run([real_cli, "actions"], capture_output=True, text=True)
                assert old.returncode == 1 and "Usage:" in old.stdout + old.stderr, old
                tm("bind-key", "a", "display-popup", "-E", real_cli + " actions")
                tm("send-keys", "-t", "screen:1.1", "C-t", "a")
                time.sleep(1)
                assert "┌" not in tm("capture-pane", "-p", "-t", "screen:1.1"), "old popup stayed open"
                tm("bind-key", "a", *binding)
                print("PASS: installed CLI rejects old actions command (exit 1); old popup disappears")
            for value, expected in (("1", "ACTION POPUP FIXTURE"), ("0", "No current Action Required entries."),
                                    ("error", "unavailable" if real_cli else "actual CLI failure fixture")):
                count.write_text(value + "\n")
                if real_cli:
                    import json
                    origins = Path(os.environ["AGENT_CONFIG_OCP_ORIGINS"])
                    origin = origins / "test.json"
                    origin.write_text(json.dumps(dict(workspace=str(count.parent / "cockpit-workspace"), adapter="codex", session="test")))
                    Path(str(origin) + ".display").write_text(json.dumps(dict(name="Planner fixture")))
                    folder = Path(str(origin) + ".actions")
                    folder.mkdir(exist_ok=True)
                    entry = folder / "test.json"
                    if value == "1":
                        entry.write_text(json.dumps(dict(id="1" * 32, origin=str(origin), status="open", category="decision",
                            title="ACTION POPUP FIXTURE", request="Read the current request", candidates=["Keep", "Change"])))
                        second = folder / "zsecond.json"
                        second.write_text(json.dumps(dict(id="4" * 32, origin=str(origin), status="open", category="permission",
                            title="SECOND ENTRY", request="Second request detail")))
                        # Sent requests and other workspaces must not leak into this view.
                        (folder / "sent.json").write_text(json.dumps(dict(id="2" * 32, origin=str(origin), status="open",
                            category="decision", title="HIDDEN SENT", request="hidden", delivery="sent")))
                        other = origins / "other.json"
                        other.write_text(json.dumps(dict(workspace=str(count.parent), adapter="codex", session="other")))
                        other_folder = Path(str(other) + ".actions")
                        other_folder.mkdir(exist_ok=True)
                        (other_folder / "test.json").write_text(json.dumps(dict(id="3" * 32, origin=str(other), status="open",
                            category="decision", title="HIDDEN WORKSPACE", request="hidden")))
                    elif value == "0":
                        entry.unlink()
                        second.unlink()
                    else:
                        origin.write_text("invalid json")
                tm("send-keys", "-t", "screen:1.1", "C-t", "a")
                time.sleep(1)
                screen = tm("capture-pane", "-p", "-t", "screen:1.1")
                assert expected in screen, (expected, screen)
                assert "HIDDEN" not in screen, screen
                if value == "1":
                    assert "[Permit]" in screen, screen
                    if not real_cli:
                        assert '[Decide] Test | ACTION POPUP FIXTURE' in screen, screen
                        for category in ('Merge', 'Manual', 'Permit', 'Decide', 'Verify'):
                            assert '[' + category + ']' in screen, (category, screen)
                    if os.environ.get("TMUX_ACTION_TEST_NAMES"):
                        assert "Planner fixture" in screen, screen
                    assert "Read the current request" in screen, screen
                    assert "Second request detail" not in screen, "details are not selection-specific"
                    tm("send-keys", "-t", "screen:1.1", "j")
                    time.sleep(0.3)
                    assert "Second request detail" in tm("capture-pane", "-p", "-t", "screen:1.1"), "selection did not update preview"
                    tm("send-keys", "-t", "screen:1.1", "k")
                    time.sleep(0.3)
                    assert "Read the current request" in tm("capture-pane", "-p", "-t", "screen:1.1"), "k did not restore first preview"
                    tm("send-keys", "-t", "screen:1.1", "z", "j")
                    time.sleep(0.3)
                    assert "Second request detail" in tm("capture-pane", "-p", "-t", "screen:1.1"), "typing filtered the selection list"

                time.sleep(0.4)
                visible = "Second request detail" if value == "1" else expected
                assert visible in tm("capture-pane", "-p", "-t", "screen:1.1"), "popup closed before reading"
                tm("send-keys", "-t", "screen:1.1", "q")
                time.sleep(0.3)
                assert visible not in tm("capture-pane", "-p", "-t", "screen:1.1"), "q did not close popup"
                print(f"PASS: Prefix+a stays readable for {value}; q closes ({expected})")

            if not real_cli:
                import json
                count.write_text("1\n")
                submissions = count.parent / "submissions"
                tm("send-keys", "-t", "screen:1.1", "C-t", "a")
                time.sleep(0.5)
                tm("send-keys", "-t", "screen:1.1", "x")
                time.sleep(0.3)
                assert 'Free-form result' in tm('capture-pane', '-p', '-t', 'screen:1.1')
                tm("send-keys", "-t", "screen:1.1", "Enter")
                time.sleep(0.3)
                assert not (count.parent / 'cleanups').exists(), 'default Cancel called cleanup API'
                tm("send-keys", "-t", "screen:1.1", "x")
                time.sleep(0.3)
                tm("send-keys", "-t", "screen:1.1", "j", "Enter")
                time.sleep(0.3)
                assert 'Expected list or submit' in tm('capture-pane', '-p', '-t', 'screen:1.1')
                cleaned = [json.loads(line) for line in (count.parent / 'cleanups').read_text().splitlines()]
                assert cleaned == [dict(op='cleanup', id='first', revision='snapshot-1', choice='withdraw')], cleaned
                tm("send-keys", "-t", "screen:1.1", "q")
                time.sleep(0.3)
                refreshed = tm('capture-pane', '-p', '-t', 'screen:1.1')
                assert 'ACTION POPUP FIXTURE' in refreshed and 'SECOND ENTRY' in refreshed, refreshed
                print('PASS: older API cleanup error displayed; rows refreshed; normal Space/Enter remain usable')
                tm("send-keys", "-t", "screen:1.1", "Space")
                time.sleep(0.5)
                assert "Owner unavailable" in tm("capture-pane", "-p", "-t", "screen:1.1")
                requests = (count.parent / "navigation").read_text().splitlines()
                assert [json.loads(line) for line in requests] == [dict(op="navigate", origin="/first", id="first")]
                assert not submissions.exists(), "Space sent a response"
                tm("send-keys", "-t", "screen:1.1", "q")
                time.sleep(0.4)
                tm("send-keys", "-t", "screen:1.1", "q")
                time.sleep(0.3)
                listed = subprocess.check_output(["agent-task", "action-web", "--workspace", str(count.parent / "cockpit-workspace")],
                                                 input='{"op": "list"}', text=True)
                popup_items = count.parent / "popup-items"
                popup_items.write_text(json.dumps(json.loads(listed)["items"][:2]))
                tm("send-keys", "-t", "screen:1.1", "C-t", "a")
                time.sleep(0.5)
                tm("send-keys", "-t", "screen:1.1", "Enter")
                time.sleep(0.4)
                assert "Choose response" in tm("capture-pane", "-p", "-t", "screen:1.1")
                tm("send-keys", "-t", "screen:1.1", "q")
                time.sleep(0.3)
                assert not submissions.exists(), "cancel sent a response"
                tm("send-keys", "-t", "screen:1.1", "Enter")
                time.sleep(0.3)
                tm("send-keys", "-t", "screen:1.1", "Enter")
                time.sleep(0.4)
                sent = [json.loads(line) for line in submissions.read_text().splitlines()]
                assert sent == [dict(op="submit", id="first", revision="snapshot-1", choice="candidate", answer="Keep")], sent
                screen = tm("capture-pane", "-p", "-t", "screen:1.1")
                assert "Second request detail" in screen and "ACTION POPUP FIXTURE" not in screen, ("remaining action missing", screen)
                tm("send-keys", "-t", "screen:1.1", "Enter")
                time.sleep(0.3)
                assert "Literal permitted reply" in tm("capture-pane", "-p", "-t", "screen:1.1")
                tm("send-keys", "-t", "screen:1.1", "Enter")
                time.sleep(0.4)
                sent = [json.loads(line) for line in submissions.read_text().splitlines()]
                assert sent[-1] == dict(op="submit", id="second", revision="snapshot-2", choice="registered"), sent
                screen = tm("capture-pane", "-p", "-t", "screen:1.1")
                assert "No current" not in screen and "┌" not in screen, ("last response left popup open", screen)
                popup_items.unlink()
                tm("send-keys", "-t", "screen:1.1", "C-t", "a")
                time.sleep(0.5)
                (count.parent / "reject-submit").touch()
                tm("send-keys", "-t", "screen:1.1", "Enter")
                time.sleep(0.3)
                tm("send-keys", "-t", "screen:1.1", "Enter")
                time.sleep(0.4)
                assert "Action changed; refresh" in tm("capture-pane", "-p", "-t", "screen:1.1"), "submission failure hidden"
                tm("send-keys", "-t", "screen:1.1", "q")
                time.sleep(0.3)
                tm("send-keys", "-t", "screen:1.1", "q")
                print("PASS: Enter chooses response; cancel sends nothing; exact candidate/registered submits; stale error stays visible")

    finally:
        tm("kill-session", "-t", "screen")
        tm("kill-session", "-t", "dense")
PYTEST

# Exercise the actual public CLI and worker transport, not a mocked submission.
if [ -n "${TMUX_ACTION_TEST_CLI:-}" ]; then
ROOT="$ROOT" python3 - <<'PYTEST'
import json
import os
from pathlib import Path
import shlex
import subprocess
import sys
import time

cli = Path(os.environ['TMUX_ACTION_TEST_CLI']).resolve()
sys.path.insert(0, str(cli.parents[1] / 'tests'))
from test_worker_owned_delegation import WorkerOwned

case = WorkerOwned()
try:
    # Keep fixture server startup independent of the outer test configuration.
    outer_home = Path(os.environ['HOME'])
    os.environ['PATH'] = os.pathsep.join(part for part in os.environ['PATH'].split(os.pathsep) if part != str(outer_home / 'bin'))
    clean_home = outer_home / 'worker-fixture-home'
    clean_home.mkdir()
    os.environ['HOME'] = str(clean_home)
    case.setUp()
    home = case.base / 'home'
    (home / '.local/bin').mkdir(parents=True)
    (home / '.local/bin/agent-task').symlink_to(cli)
    (home / 'cockpit-workspace').symlink_to(case.base)
    case.env.update(HOME=str(home), AGENT_CONFIG_OCP_ORIGINS=str(case.origin.parent))
    item = case.action(dict(op='set', worker=case.identity, category='decision',
                           title='REAL WORKER REQUEST', request='Choose the literal response', candidates=['Exact selected answer']))
    for key in ('HOME', 'XDG_STATE_HOME', 'AGENT_CONFIG_OCP_ORIGINS'):
        case.tmux('set-environment', '-g', key, case.env[key])
    case.tmux('set-option', '-g', 'default-terminal', 'xterm-256color')
    case.tmux('set-option', '-g', 'prefix', 'C-t')
    for name, color in [('white', '#f4f4f4'), ('fg', '#222222'), ('accent', '#1bafb5')]:
        case.tmux('set-option', '-g', '@color_' + name, color)
    case.tmux('set-option', '-g', '@dotfiles_root', os.environ['ROOT'])
    binding = next(line for line in (Path(os.environ['ROOT'])/'home/.tmux.conf').read_text().splitlines() if line.startswith('bind-key a '))
    subprocess.run(['tmux', '-S', case.socket, 'source-file', '-'], input=binding+'\n', text=True, check=True)
    decoy = case.tmux('split-window', '-d', '-t', case.pane, '-P', '-F', '#{pane_id}', 'sleep 120')
    case.tmux('select-pane', '-t', decoy)
    case.tmux('new-session', '-d', '-s', 'ui', '-x', '160', '-y', '30', 'sleep 120')
    screen_pane = case.tmux('new-session', '-d', '-s', 'screen', '-P', '-F', '#{pane_id}', '-x', '160', '-y', '30',
              shlex.join(['env', '-u', 'TMUX', 'tmux', '-S', case.socket, 'attach-session', '-t', 'ui']))
    def screen():
        return case.tmux('capture-pane', '-p', '-t', screen_pane)
    def keys(*values):
        case.tmux('send-keys', '-t', screen_pane, *values)
    time.sleep(.4)
    keys('C-t', 'a')
    case.wait(lambda: 'REAL WORKER REQUEST' in screen())
    if os.environ.get('TMUX_ACTION_TEST_NAMES'):
        assert 'feat/worker' in screen(), screen()
    before_cleanup = case.action(dict(op='list'))
    keys('x')
    try:
        case.wait(lambda: 'Free-form result' in screen() and 'Cancel' in screen())
    except AssertionError:
        raise AssertionError('x did not open cleanup choices: ' + screen())
    keys('Enter')
    case.wait(lambda: 'Space: owner' in screen())
    assert case.action(dict(op='list')) == before_cleanup, 'default Cancel changed action records'
    assert case.received() == 0, 'cleanup Cancel sent a reply'
    print('PASS: x opens cleanup menu; default Cancel writes nothing and sends nothing')
    keys('x')
    case.wait(lambda: 'Free-form result' in screen())
    keys('q')
    case.wait(lambda: 'Space: owner' in screen())
    keys('x')
    case.wait(lambda: 'Free-form result' in screen())
    keys('j', 'j', 'j', 'Enter')
    case.wait(lambda: 'Result (Ctrl-C cancels):' in screen())
    keys('Space', 'Enter')
    case.wait(lambda: 'Space: owner' in screen())
    assert case.action(dict(op='list')) == before_cleanup, 'q or blank result changed action records'
    assert case.received() == 0, 'q or blank result sent a reply'
    print('PASS: cleanup q and blank free-form result preserve records and send nothing')
    case.tmux('set-option', '-p', '-t', case.pane, '@codex_delegate_task', 'different')
    keys('Space')
    case.wait(lambda: 'Cannot open owner' in screen())
    assert 'ui' in case.tmux('list-clients', '-F', '#{session_name}'), 'stale pane changed focus'
    assert case.received() == 0, 'stale navigation sent reply'
    case.tmux('set-option', '-p', '-t', case.pane, '@codex_delegate_task', case.identity)
    keys('q')
    case.wait(lambda: 'Space: owner' in screen())
    print('PASS: stale worker pane rejected visibly without changing focus or sending')
    keys('Space')
    case.wait(lambda: case.tmux('display-message', '-p', '-t', 'isolated', '#{pane_id}') == case.pane
              and 'isolated' in case.tmux('list-clients', '-F', '#{session_name}'))
    assert case.received() == 0, 'Space sent a reply'
    assert case.action(dict(op='list'))[0]['status'] == 'open', 'Space resolved action'
    case.tmux('switch-client', '-t', 'ui')
    keys('C-t', 'a')
    case.wait(lambda: 'REAL WORKER REQUEST' in screen())
    print('PASS: Space focuses exact worker pane without sending or resolving')
    keys('q')
    case.wait(lambda: 'REAL WORKER REQUEST' not in screen())
    original_path = Path(str(case.origin) + '.actions') / (item['id'] + '.json')
    original_bytes = original_path.read_bytes()
    def web_rows():
        result = subprocess.run([str(cli), 'action-web', '--workspace', str(case.base)],
                                input=json.dumps(dict(op='list')), env=case.env, text=True, capture_output=True)
        assert result.returncode == 0, result.stdout + result.stderr
        return json.loads(result.stdout)['items']
    for choice, moves in [('withdraw', 1), ('done', 2), ('result', 3)]:
        target = case.action(dict(op='set', worker=case.identity, category='manual',
                                 title='CLEANUP TARGET ' + choice, request='Record isolated cleanup only'))
        rows = web_rows()
        row = next(row for row in rows if row['id'] == target['id'])
        keys('C-t', 'a')
        case.wait(lambda: 'CLEANUP TARGET ' + choice in screen())
        keys(*(['j'] * rows.index(row)), 'x')
        case.wait(lambda: 'Free-form result' in screen())
        assert 'Record isolated cleanup only' in screen(), screen()
        target_path = Path(str(case.origin) + '.actions') / (target['id'] + '.json')
        if choice == 'withdraw':
            # Change the selected record while its confirmation is open.
            target = case.action(dict(op='set', id=target['id'], worker=case.identity, category='manual',
                                     title=target['title'], request='Changed cleanup request'))
            changed_bytes = target_path.read_bytes()
            keys('j', 'Enter')
            case.wait(lambda: 'Action changed; refresh' in screen())
            assert target_path.read_bytes() == changed_bytes, 'stale cleanup mutated record'
            assert case.received() == 0, 'stale cleanup sent a reply'
            keys('q')
            case.wait(lambda: 'Space: owner' in screen() and 'CLEANUP TARGET' in screen())
            rows = web_rows()
            row = next(row for row in rows if row['id'] == target['id'])
            keys(*(['j'] * rows.index(row)), 'x')
            case.wait(lambda: 'Free-form result' in screen())
            assert 'Changed cleanup request' in screen(), screen()
            print('PASS: actual CLI rejects stale cleanup; error visible; refreshed rows retain other entry')
        keys(*(['j'] * moves), 'Enter')
        if choice == 'result':
            case.wait(lambda: 'Result (Ctrl-C cancels):' in screen())
            keys('Observed isolated result', 'Enter')
        case.wait(lambda: 'Space: owner' in screen() and 'CLEANUP TARGET' not in screen())
        saved = json.loads(target_path.read_text())
        assert saved['status'] == 'resolved' and saved['cleanup']['choice'] == choice, saved
        assert saved['cleanup']['revision'] == row['revision'], saved
        assert saved['cleanup']['answer'] == ('Observed isolated result' if choice == 'result' else ''), saved
        assert 'delivery' not in saved, saved
        assert original_path.read_bytes() == original_bytes, 'cleanup changed unaffected action'
        assert [row['id'] for row in web_rows()] == [item['id']], 'cleanup removed another row'
        assert case.received() == 0, 'cleanup sent a reply to worker'
        assert 'REAL WORKER REQUEST' in screen(), screen()
        keys('q')
        case.wait(lambda: 'REAL WORKER REQUEST' not in screen())
        print('PASS: x ' + choice + ' -> actual CLI resolves selected id/revision; another row stays; no reply delivered')
    keys('C-t', 'a')
    case.wait(lambda: 'REAL WORKER REQUEST' in screen())
    keys('Enter')
    case.wait(lambda: 'Choose response' in screen())
    assert case.received() == 0, 'opening response choices sent to worker'
    keys('Enter')
    try:
        case.wait(lambda: case.received() == 1)
    except AssertionError:
        raise AssertionError(screen())
    received = (case.base/'received').read_text()
    assert 'Exact selected answer' in received, received
    case.wait(lambda: '┌' not in screen())
    keys('C-t', 'a')
    case.wait(lambda: 'No current Action Required entries.' in screen())
    keys('Enter')
    time.sleep(.3)
    assert case.received() == 1, 'empty-state Enter duplicated send'
    print('PASS: prefix+a -> fzf Enter -> public CLI submit -> exact isolated dummy worker received selected answer once, without Neovim')
finally:
    case.doCleanups()
PYTEST
fi

echo 'PASS: tmux agent status'
