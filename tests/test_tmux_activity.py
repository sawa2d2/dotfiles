#!/usr/bin/env python3
"""Exercise activity hooks against an isolated real tmux server and real zsh."""

import json
import os
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
SCRIPT = REPO / "bin/tmux-bin/tmux-activity"


@unittest.skipUnless(shutil.which("tmux"), "requires tmux")
class SnapshotTests(unittest.TestCase):
    def test_install_and_capture_preserve_metadata(self):
        with tempfile.TemporaryDirectory() as directory:
            home = Path(directory)
            socket = str(home / "socket")
            env = dict(os.environ, HOME=directory)
            env.pop("TMUX", None)

            def tm(*args):
                return subprocess.check_output(
                    ["tmux", "-S", socket, *args], env=env, text=True, timeout=15
                )

            expected = []
            try:
                for index in range(2):
                    # Literal escape-like text must stay distinct from controls.
                    name = f'session {index} "é" | end'
                    window = f'window {index} "雪" | end'
                    cwd = home / (
                        f'cwd {index} \\037 \\036 \\n \\u001f " 雪 '
                        + "".join(chr(code) for code in (*range(1, 32), 127))
                    )
                    cwd.mkdir()
                    sid, wid, pid = (
                        tm(
                            "-f",
                            "/dev/null",
                            "new-session",
                            "-d",
                            "-P",
                            "-F",
                            "#{session_id} #{window_id} #{pane_id}",
                            "-s",
                            name,
                            "-n",
                            window,
                            "-c",
                            str(cwd),
                            "sleep 60",
                        )
                        .strip()
                        .split()
                    )
                    invocation = f'invocation {index} \\n " \x1e\x1f\n雪'
                    tm(
                        "set-option",
                        "-w",
                        "-t",
                        wid,
                        "@tload_trace",
                        json.dumps({"invocation": invocation}, ensure_ascii=False),
                    )
                    expected.append((sid, wid, pid, name, window, str(cwd), invocation))

                for mode in ("install", "capture"):
                    args = [socket]
                    if mode == "capture":
                        args += [
                            tm("show-options", "-gqv", "@activity_server").strip(),
                            "regression",
                        ]
                    result = subprocess.run(
                        [sys.executable, str(SCRIPT), mode, *args],
                        env=env,
                        capture_output=True,
                        text=True,
                        timeout=15,
                    )
                    self.assertEqual(result.returncode, 0, result.stderr)
                events = [
                    json.loads(line)
                    for line in (home / ".local/state/tmux/activity/trace.log")
                    .read_text()
                    .splitlines()
                ]
                metadata = {e["metadata"]["id"]: e["metadata"] for e in events}
                self.assertEqual(len(events), 6)  # No changes on the second capture.
                for sid, wid, pid, name, window, cwd, invocation in expected:
                    self.assertEqual(metadata[sid]["name"], name)
                    self.assertEqual(metadata[wid]["name"], window)
                    pane = metadata[pid]
                    self.assertEqual(pane["window_id"], wid)
                    self.assertEqual(pane["window_name"], window)
                    self.assertEqual(pane["cwd"], cwd)
                    self.assertEqual(pane["command"], "sleep")
                    self.assertEqual(pane["tload_invocation"], invocation)
                    self.assertEqual(
                        pane["links"],
                        [
                            {
                                "session_id": sid,
                                "session_name": name,
                                "window_index": "0",
                            }
                        ],
                    )
            finally:
                subprocess.run(
                    ["tmux", "-S", socket, "kill-server"],
                    env=env,
                    capture_output=True,
                    timeout=15,
                )
                time.sleep(0.15)


@unittest.skipUnless(
    shutil.which("tmux") and shutil.which("zsh"), "requires tmux and zsh"
)
class ActivityTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.home = Path(self.temp.name)
        self.socket = str(self.home / "socket")
        bindir = self.home / "bin"
        bindir.mkdir()
        (bindir / "python3").symlink_to(sys.executable)
        self.env = dict(
            os.environ,
            HOME=str(self.home),
            DOTPATH=str(REPO),
            PATH=str(bindir) + os.pathsep + os.environ["PATH"],
        )
        for key in ("TMUX", "TMUX_PANE", "DOTFILES_ACTIVITY_SHELL", "ZDOTDIR"):
            self.env.pop(key, None)
        (self.home / ".tmux.conf").symlink_to(REPO / "home/.tmux.conf")
        (self.home / ".zshrc").write_text(
            'PROMPT="READY> "\nautoload -Uz add-zsh-hook\n'
            'other_precmd() { print -r -- yes >> "$HOME/other-hook"; }\n'
            "add-zsh-hook precmd other_precmd\n"
            'source "$DOTPATH/home/.zsh.d/tmux-activity.zsh"\n'
            'source "$DOTPATH/home/.zsh.d/tmux-activity.zsh"\n'
        )
        self.a = self.home / "cwd a"
        self.b = self.home / "cwd b"
        self.a.mkdir()
        self.b.mkdir()
        self.tm(
            "-f",
            str(self.home / ".tmux.conf"),
            "new-session",
            "-d",
            "-s",
            "alpha",
            "-n",
            "first",
            "-c",
            str(self.a),
            "zsh -i",
        )
        self.wait(lambda: any(e["event"] == "created" for e in self.events()))
        self.sid, self.wid, self.pid = (
            self.tm(
                "display-message",
                "-p",
                "-t",
                "alpha:",
                "#{session_id} #{window_id} #{pane_id}",
            )
            .strip()
            .split()
        )
        self.wait(lambda: (self.home / "other-hook").exists())

    def tearDown(self):
        subprocess.run(
            ["tmux", "-S", self.socket, "kill-server"],
            env=self.env,
            capture_output=True,
        )
        # Detached writers must finish before removing their temporary HOME.
        time.sleep(0.15)
        self.temp.cleanup()

    def tm(self, *args):
        result = subprocess.run(
            ["tmux", "-S", self.socket, *args],
            env=self.env,
            capture_output=True,
            text=True,
            timeout=15,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout

    def events(self):
        log = self.home / ".local/state/tmux/activity/trace.log"
        return (
            [json.loads(line) for line in log.read_text().splitlines()]
            if log.exists()
            else []
        )

    def wait(self, predicate):
        for _ in range(100):
            if predicate():
                return
            time.sleep(0.05)
        self.fail("timed out waiting for activity evidence")

    def pane_event(self, event, pid):
        return [
            e
            for e in self.events()
            if e["event"] == event
            and e.get("metadata", {}).get("kind") == "pane"
            and e["metadata"]["id"] == pid
        ]

    def send(self, command):
        self.tm("send-keys", "-t", self.pid, command, "Enter")

    def test_lifecycle_shell_and_reload(self):
        server = self.tm("show-options", "-gqv", "@activity_server").strip()
        self.assertTrue(server)
        first = self.pane_event("created", self.pid)[0]
        self.assertEqual(first["metadata"]["cwd"], str(self.a))
        self.assertEqual(first["metadata"]["window_id"], self.wid)
        self.assertEqual(first["metadata"]["links"][0]["session_id"], self.sid)
        for color in (
            "bg",
            "fg",
            "white",
            "active",
            "prefix",
            "accent",
            "border_active",
        ):
            self.tm("set-option", "-g", "@color_" + color, "black")
        self.tm("source-file", str(self.home / ".tmux.conf"))
        self.assertEqual(
            self.tm("show-options", "-gqv", "@activity_server").strip(), server
        )
        hooks = self.tm("show-hooks", "-g")
        self.assertEqual(hooks.count("after-split-window[90]"), 1)
        self.assertIn("session-created[0]", hooks)
        self.assertIn("after-select-window[0]", hooks)
        self.assertIn("tmux-renumber-sessions", hooks)
        self.assertIn("tmux-session activate", hooks)
        self.send("cd " + shlex.quote(str(self.b)))
        self.wait(lambda: any(e["event"] == "cwd-changed" for e in self.events()))
        cd = next(e for e in self.events() if e["event"] == "cwd-changed")
        self.assertEqual(cd["observed"]["cwd"], str(self.b))
        self.assertEqual(cd["pane_id"], self.pid)
        self.send("sleep 0.2 # SECRET_ARGUMENT")
        self.wait(
            lambda: any(
                e["event"] == "command-finish" and e["observed"]["command"] == "sleep"
                for e in self.events()
            )
        )
        sleep = [
            e
            for e in self.events()
            if e["event"].startswith("command-") and e["observed"]["command"] == "sleep"
        ]
        self.assertEqual(
            sorted(e["event"] for e in sleep), ["command-finish", "command-start"]
        )
        self.assertEqual(len({e["sequence"] for e in sleep}), 1)
        self.assertEqual(sleep[0]["observed"]["cwd"], str(self.b))
        self.assertNotIn("SECRET_ARGUMENT", json.dumps(self.events()))
        self.assertGreater(len((self.home / "other-hook").read_text().splitlines()), 1)
        self.tm(
            "new-session",
            "-d",
            "-s",
            "beta",
            "-n",
            "second",
            "-c",
            str(self.b),
            "sleep 60",
        )
        sid2, wid2 = (
            self.tm(
                "display-message", "-p", "-t", "beta:", "#{session_id} #{window_id}"
            )
            .strip()
            .split()
        )
        self.assertNotEqual(sid2, self.sid)
        split = self.tm(
            "split-window",
            "-d",
            "-P",
            "-F",
            "#{pane_id}",
            "-t",
            self.pid,
            "-c",
            str(self.a),
            "sleep 60",
        ).strip()
        self.wait(lambda: bool(self.pane_event("created", split)))
        self.assertEqual(
            self.pane_event("created", split)[0]["metadata"]["cwd"], str(self.a)
        )
        self.tm("rename-session", "-t", sid2, "renamed-session")
        self.wait(
            lambda: any(
                e.get("metadata", {}).get("name") == "renamed-session"
                for e in self.events()
            )
        )
        self.tm("rename-window", "-t", wid2, "renamed-window")
        self.wait(
            lambda: any(
                e.get("metadata", {}).get("name") == "renamed-window"
                for e in self.events()
            )
        )
        self.tm("join-pane", "-d", "-s", split, "-t", wid2)
        self.wait(
            lambda: any(
                e["metadata"]["window_id"] == wid2
                for e in self.pane_event("changed", split)
            )
        )
        moved = self.pane_event("changed", split)[-1]["metadata"]
        self.assertEqual(moved["links"][0]["session_name"], "renamed-session")
        self.assertEqual(moved["command"], "sleep")
        self.tm(
            "set-option",
            "-w",
            "-t",
            wid2,
            "@tload_trace",
            json.dumps({"invocation": "test-restore", "session": "saved"}),
        )
        self.tm("new-window", "-d", "-t", sid2 + ":", "sleep 60")
        self.tm("move-window", "-s", wid2, "-t", self.sid + ":8")
        self.wait(
            lambda: any(
                e["metadata"]["links"][0]["session_id"] == self.sid
                and e["metadata"].get("tload_invocation") == "test-restore"
                for e in self.pane_event("changed", split)
            )
        )
        moved = self.pane_event("changed", split)[-1]["metadata"]
        self.tm("kill-pane", "-t", split)
        self.wait(lambda: bool(self.pane_event("closed", split)))
        closed = self.pane_event("closed", split)[0]
        self.assertEqual(closed["source"], "cached")
        self.assertEqual(closed["metadata"], moved)
        self.assertIn("observed_at", closed)
        self.send("exit")
        self.wait(lambda: bool(self.pane_event("closed", self.pid)))
        self.assertEqual(
            self.pane_event("closed", self.pid)[0]["metadata"]["cwd"], str(self.b)
        )
        self.tm("new-session", "-d", "-s", "keeper", "sleep 60")
        self.tm("kill-session", "-t", sid2)
        self.wait(
            lambda: any(
                e["event"] == "closed" and e.get("metadata", {}).get("id") == sid2
                for e in self.events()
            )
        )
        self.assertEqual({e["server"] for e in self.events()}, {server})
        self.assertTrue(all("time" in e for e in self.events()))

    def test_shell_observation_survives_closure_without_structural_refresh(self):
        self.tm("new-session", "-d", "-s", "keeper", "sleep 60")
        self.send("cd " + shlex.quote(str(self.b)))
        self.wait(
            lambda: any(
                e["event"] == "command-finish" and e["observed"]["command"] == "cd"
                for e in self.events()
            )
        )
        self.tm("kill-pane", "-t", self.pid)
        self.wait(lambda: bool(self.pane_event("closed", self.pid)))
        closed = self.pane_event("closed", self.pid)[0]
        self.assertEqual(closed["shell_observed"]["cwd"], str(self.b))
        self.assertEqual(closed["source"], "cached")

    @unittest.skipUnless(shutil.which("nvim"), "requires nvim")
    def test_nvim_start_and_finish_in_existing_pane(self):
        self.send("nvim -u NONE -i NONE -n")
        self.wait(
            lambda: any(
                e["event"] == "command-start" and e["observed"]["command"] == "nvim"
                for e in self.events()
            )
        )
        self.assertEqual(
            self.tm(
                "display-message", "-p", "-t", self.pid, "#{pane_current_command}"
            ).strip(),
            "nvim",
        )
        self.tm("send-keys", "-t", self.pid, "Escape", ":qa!", "Enter")
        self.wait(
            lambda: any(
                e["event"] == "command-finish" and e["observed"]["command"] == "nvim"
                for e in self.events()
            )
        )
        events = [
            e for e in self.events() if e.get("observed", {}).get("command") == "nvim"
        ]
        self.assertEqual(len(events), 2)
        self.assertTrue(
            all(
                e["pane_id"] == self.pid and e["observed"]["cwd"] == str(self.a)
                for e in events
            )
        )
        self.assertTrue(all(" -u " not in json.dumps(e) for e in events))

    def test_linked_windows_and_existing_hooks(self):
        self.tm("new-session", "-d", "-s", "9", "sleep 60")
        self.wait(
            lambda: (
                "0" in self.tm("list-sessions", "-F", "#{session_name}").splitlines()
            )
        )
        other = self.tm("display-message", "-p", "-t", "=0:", "#{session_id}").strip()
        self.tm("link-window", "-s", self.wid, "-t", other + ":5")
        self.wait(
            lambda: any(
                len(e["metadata"]["links"]) == 2
                for e in self.pane_event("changed", self.pid)
            )
        )
        linked = self.pane_event("changed", self.pid)[-1]["metadata"]
        self.assertEqual(
            {link["session_id"] for link in linked["links"]}, {self.sid, other}
        )
        self.assertEqual(
            linked["index"],
            self.tm("display-message", "-p", "-t", self.pid, "#{pane_index}").strip(),
        )
        self.tm("set-option", "-w", "-t", self.wid, "@agent_attention", "1")
        self.tm("select-window", "-t", self.sid + ":1")
        self.wait(
            lambda: (
                not self.tm(
                    "show-options", "-wqv", "-t", self.wid, "@agent_attention"
                ).strip()
            )
        )
        self.tm("unlink-window", "-t", other + ":5")
        self.wait(
            lambda: (
                len(self.pane_event("changed", self.pid)[-1]["metadata"]["links"]) == 1
            )
        )
        self.assertFalse(self.pane_event("closed", self.pid))

    def test_server_restart_identity(self):
        old = self.tm("show-options", "-gqv", "@activity_server").strip()
        self.tm("kill-server")
        time.sleep(0.15)
        self.tm(
            "-f",
            str(self.home / ".tmux.conf"),
            "new-session",
            "-d",
            "-s",
            "fresh",
            "sleep 60",
        )
        new = self.tm("show-options", "-gqv", "@activity_server").strip()
        self.assertNotEqual(old, new)
        stale = subprocess.run(
            [sys.executable, str(SCRIPT), "capture", self.socket, old, "late-old-hook"],
            env=self.env,
            capture_output=True,
            text=True,
        )
        self.assertEqual(stale.returncode, 1)
        self.assertIn("server instance changed", stale.stderr)

        self.wait(
            lambda: any(
                e["server"] == new and e["event"] == "created" for e in self.events()
            )
        )
        self.assertTrue(any(e["server"] == old for e in self.events()))
        ids = {
            identity: {
                e["metadata"]["id"]
                for e in self.events()
                if e["server"] == identity
                and e["event"] == "created"
                and e["metadata"]["kind"] == "pane"
            }
            for identity in (old, new)
        }
        self.assertIn("%0", ids[old] & ids[new])


if __name__ == "__main__":
    unittest.main()
