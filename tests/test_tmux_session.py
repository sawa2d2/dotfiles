#!/usr/bin/env python3
"""Regression tests for tmux-session's allowlisted process restoration."""

import importlib.util
import io
import json
import os
import pty
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from contextlib import redirect_stderr, redirect_stdout
from importlib.machinery import SourceFileLoader
from pathlib import Path
from unittest.mock import patch

SCRIPT = Path(__file__).resolve().parents[1] / "bin/tmux-bin/tmux-session"
spec = importlib.util.spec_from_loader(
    "tmux_session", SourceFileLoader("tmux_session", str(SCRIPT))
)
tmux_session = importlib.util.module_from_spec(spec)
spec.loader.exec_module(tmux_session)


class TraceCLITests(unittest.TestCase):
    def test_rotation_preserves_history_and_bounds_archives(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / ".local/state/tmux/sessions"
            root.mkdir(parents=True)
            for i in range(6):
                marker = json.dumps({"marker": i}) + "\n"
                (root / "trace.log").write_text(marker * (tmux_session.LOG_BYTES // len(marker) + 1))
                result = subprocess.run(
                    [sys.executable, str(SCRIPT), "info", "absent"],
                    env={**os.environ, "HOME": tmp}, capture_output=True, text=True,
                )
                self.assertEqual(result.returncode, 1)
                entries = [json.loads(line) for line in (root / "trace.log").read_text().splitlines()]
                failure = entries[-1]
                self.assertEqual(failure["event"], "process_failed")
                self.assertEqual(failure["error_type"], "FileNotFoundError")
                self.assertTrue(failure["frames"])
                self.assertEqual((root / "trace.log.1").read_text().splitlines()[0], marker.strip())
            self.assertEqual(len(list(root.glob("trace.log*"))), 5)
            self.assertEqual(json.loads((root / "trace.log.4").read_text().splitlines()[0])["marker"], 2)


class RestoreCommandTests(unittest.TestCase):
    def test_direct_bob(self):
        self.assertEqual(tmux_session.restorable_command({"command": "bob"}), "bob")

    def test_node_bob_resume(self):
        pane = {
            "command": "node",
            "argv": [
                "node",
                "/home/ts/.nvm/versions/node/v24.22.0/bin/bob",
                "chat",
                "--resume",
                "latest",
                "--auto-approve",
            ],
        }
        self.assertEqual(
            tmux_session.restorable_command(pane),
            "bob chat --resume latest --auto-approve",
        )

    def test_legacy_yolo_resume_restores_plain_bob(self):
        # The agent-config bob launcher resumes the latest task by default.
        pane = {
            "command": "node",
            "argv": ["node", "/tmp/bob", "chat", "--resume", "latest", "--yolo"],
        }
        self.assertEqual(tmux_session.restorable_command(pane), "bob")

    def test_unapproved_bob_arguments_are_not_replayed(self):
        pane = {"command": "node", "argv": ["node", "/tmp/bob", "--dangerous", "x"]}
        self.assertEqual(tmux_session.restorable_command(pane), "bob")

    def test_unrelated_node_process_is_not_restarted(self):
        pane = {"command": "node", "argv": ["node", "/tmp/server.js"]}
        self.assertIsNone(tmux_session.restorable_command(pane))

    def test_shell_is_not_restarted(self):
        self.assertIsNone(
            tmux_session.restorable_command({"command": "bash", "argv": ["-bash"]})
        )


class MacOSProcessTests(unittest.TestCase):
    def test_node_bob_foreground_group(self):
        rows = (
            " 500 500 -zsh\n"
            " 610 610 node /Users/test/.nvm/bin/bob chat --resume latest --auto-approve\n"
            " 611 610 helper --background\n"
            " 700 700 other\n"
        )
        self.assertEqual(
            tmux_session.macos_process_rows(rows, 610)[0],
            (
                610,
                [
                    "node",
                    "/Users/test/.nvm/bin/bob",
                    "chat",
                    "--resume",
                    "latest",
                    "--auto-approve",
                ],
            ),
        )

    def test_macos_foreground_lookup_and_restore(self):
        outputs = [
            subprocess.CompletedProcess([], 0, "610\n", ""),
            subprocess.CompletedProcess(
                [],
                0,
                "500 500 -zsh\n610 610 node /Users/test/.nvm/bin/bob chat --resume latest --auto-approve\n",
                "",
            ),
        ]
        with patch.object(tmux_session.subprocess, "run", side_effect=outputs) as run:
            pane = tmux_session.macos_foreground_process(500, "node")
        self.assertEqual(run.call_count, 2)
        self.assertEqual(pane["command"], "node")
        self.assertEqual(
            tmux_session.restorable_command(pane),
            "bob chat --resume latest --auto-approve",
        )

    def test_macos_ps_failure_is_nonfatal(self):
        with patch.object(
            tmux_session.subprocess,
            "run",
            side_effect=subprocess.CalledProcessError(1, ["ps"]),
        ):
            self.assertEqual(
                tmux_session.macos_foreground_process(500, "node"),
                {"command": "node", "argv": None},
            )

    def test_macos_dispatch(self):
        with patch.object(tmux_session.sys, "platform", "darwin"):
            with patch.object(
                tmux_session,
                "macos_foreground_process",
                return_value={"command": "node", "argv": ["node", "bob"]},
            ) as probe:
                self.assertEqual(
                    tmux_session.foreground_process(500, "node"),
                    {"command": "node", "argv": ["node", "bob"]},
                )
                probe.assert_called_once_with(500, "node")


class SaveHistoryTests(unittest.TestCase):
    def test_save_keeps_newest_history_snapshots(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            snapshots = [
                {"version": 1, "session": "a/b", "saved_at": str(i), "windows": [{}]}
                for i in range(7)
            ]
            with (
                patch.object(tmux_session, "DIR", root),
                patch.object(tmux_session, "snapshot", side_effect=snapshots),
                redirect_stdout(io.StringIO()),
            ):
                for _ in snapshots:
                    tmux_session.save("a/b")

            latest = json.loads((root / "a%2Fb.json").read_text())
            self.assertEqual(latest["saved_at"], "6")
            history = sorted((root / "history" / "a%2Fb").glob("*.json"))
            self.assertEqual(
                [json.loads(p.read_text())["saved_at"] for p in history],
                ["2", "3", "4", "5", "6"],
            )
            # History must not appear as a session snapshot next to the main files.
            self.assertEqual(
                sorted(p.name for p in root.glob("*.json")), ["a%2Fb.json"]
            )


class MissingDirectoryTests(unittest.TestCase):
    def test_existing_directory_is_kept(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.assertEqual(tmux_session.working_directory(tmp), tmp)

    def test_missing_directory_falls_back_to_home(self):
        with redirect_stderr(io.StringIO()) as err:
            cwd = tmux_session.working_directory("/nonexistent/tload-test")
        self.assertEqual(cwd, str(Path.home()))
        self.assertIn("/nonexistent/tload-test", err.getvalue())

    def test_activate_uses_home_and_skips_command_for_missing_directory(self):
        options = {"@tload_cwd": "/nonexistent/tload-test", "@tload_command": "nvim"}

        def run(args, **kwargs):
            if args[:2] == ["tmux", "show-options"] and args[-1] == "@tload_pending":
                return subprocess.CompletedProcess(args, 0, "1\n", "")
            value = options.get(args[-1])
            return subprocess.CompletedProcess(
                args, 0 if value else 1, f"{value}\n", ""
            )

        calls = []

        def tm(*args):
            calls.append(args)
            return "/bin/zsh" if args[0] == "show-options" else ""

        with (
            patch.object(tmux_session.subprocess, "run", side_effect=run),
            patch.object(tmux_session, "records", return_value=[("%1",)]),
            patch.object(tmux_session, "tm", side_effect=tm),
            redirect_stderr(io.StringIO()),
        ):
            tmux_session.activate("@1")

        self.assertIn(
            ("respawn-pane", "-k", "-c", str(Path.home()), "-t", "%1", "/bin/zsh"),
            calls,
        )
        self.assertFalse(any(call[0] == "send-keys" for call in calls))


class ArgumentTests(unittest.TestCase):
    def test_yes_flag_before_or_after_session(self):
        for argv in (["info", "-y", "demo"], ["info", "demo", "-y"]):
            with (
                self.subTest(argv=argv),
                patch.object(tmux_session.sys, "argv", ["tmux-session", *argv]),
                patch.object(tmux_session, "load"),
                patch.object(tmux_session, "info") as info,
            ):
                tmux_session.main()
                info.assert_called_once_with("demo")


class BatchRestoreTests(unittest.TestCase):
    def run_restore(self, arguments, *, answer="y", missing=None):
        def load(name, source=None):
            if name == missing:
                raise FileNotFoundError(name)
            return {
                "saved_at": "2026-12-02",
                "windows": [
                    {
                        "index": 1,
                        "name": name,
                        "panes": [{"index": 0, "cwd": tmp, "command": "nvim"}],
                    }
                ],
            }

        with (
            tempfile.TemporaryDirectory() as tmp,
            patch.object(tmux_session, "DIR", Path(tmp)),
            patch.object(tmux_session.sys, "argv", ["tmux-session", *arguments]),
            patch.object(tmux_session, "load", side_effect=load) as loaded,
            patch.object(tmux_session, "exists", return_value=True),
            patch("builtins.input", return_value=answer) as prompt,
            patch.object(tmux_session.subprocess, "Popen") as popen,
            redirect_stdout(io.StringIO()) as out,
        ):
            popen.return_value.pid = 12345
            if missing:
                with self.assertRaises(FileNotFoundError):
                    tmux_session.main()
            else:
                tmux_session.main()
        return loaded, prompt, popen, out.getvalue()

    def test_batch_confirms_once_and_launches_one_detached_worker(self):
        loaded, prompt, popen, output = self.run_restore(["restore", "1", "2", "3"])
        self.assertEqual(
            [call.args[0] for call in loaded.call_args_list], ["1", "2", "3"]
        )
        prompt.assert_called_once()
        popen.assert_called_once()
        self.assertEqual(popen.call_args.args[0][2:6], ["apply", "1", "2", "3"])
        self.assertEqual(popen.call_args.args[0][6:], ["--trace-id", tmux_session.TRACE_ID])
        self.assertTrue(popen.call_args.kwargs["start_new_session"])
        self.assertIn("unsaved changes will be destroyed", output)
        self.assertIn("Allowlisted interactive commands", output)
        self.assertIn("AI CLI sessions will start fresh", output)

    def test_yes_before_or_after_names(self):
        for arguments in (
            ["restore", "-y", "1", "2", "3"],
            ["restore", "1", "2", "3", "-y"],
        ):
            with self.subTest(arguments=arguments):
                _, prompt, popen, _ = self.run_restore(arguments)
                prompt.assert_not_called()
                popen.assert_called_once()

    def test_missing_snapshot_does_not_prompt_or_launch(self):
        _, prompt, popen, _ = self.run_restore(["restore", "1", "2", "3"], missing="3")
        prompt.assert_not_called()
        popen.assert_not_called()

    def test_cancellation_does_not_launch(self):
        _, prompt, popen, output = self.run_restore(
            ["restore", "1", "2", "3"], answer="n"
        )
        prompt.assert_called_once()
        popen.assert_not_called()
        self.assertIn("Cancelled.", output)

    def test_single_target_interfaces_reject_multiple_names(self):
        for arguments in (
            ["restore", "--backup", "1", "2"],
            ["info", "1", "2"],
            ["activate", "1", "2"],
            ["apply", "1", "2", "--from", "snapshot.json"],
        ):
            with (
                self.subTest(arguments=arguments),
                patch.object(tmux_session.sys, "argv", ["tmux-session", *arguments]),
                redirect_stderr(io.StringIO()),
                self.assertRaises(SystemExit),
            ):
                tmux_session.main()


@unittest.skipUnless(shutil.which("tmux"), "tmux required")
class PreviewInterfaceTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.home = Path(self.tmp.name)
        self.socket = self.home / "tmux.sock"
        self.tmux = shutil.which("tmux")
        self.env = dict(os.environ, HOME=str(self.home))
        self.env.pop("TMUX", None)
        self.env.pop("TMUX_PANE", None)
        self.env.pop("TMUX_BACKUP_SESSIONS", None)
        self.env.pop("TLOAD_EXTRA_COMMANDS", None)
        self.env.pop("TLOAD_EXTRA_ARGV", None)
        bindir = self.home / "bin"
        bindir.mkdir()
        (bindir / "python3").symlink_to(sys.executable)
        wrapper = bindir / "tmux"
        wrapper.write_text(
            f'#!/bin/sh\nexec {shlex.quote(self.tmux)} -S {shlex.quote(str(self.socket))} "$@"\n'
        )
        wrapper.chmod(0o700)
        self.env["PATH"] = str(bindir) + os.pathsep + self.env["PATH"]
        self.saved = self.home / ".local/state/tmux/sessions"
        self.saved.mkdir(parents=True)
        self.addCleanup(self.stop_server)
        self.tm(
            "-f",
            "/dev/null",
            "new-session",
            "-d",
            "-s",
            "alpha",
            "-c",
            str(self.home),
            "/bin/sh",
        )

    def tm(self, *args):
        return subprocess.run(
            [self.tmux, "-S", str(self.socket), *args],
            env=self.env,
            capture_output=True,
            text=True,
            check=True,
        ).stdout

    def stop_server(self):
        subprocess.run(
            [self.tmux, "-S", str(self.socket), "kill-server"],
            env=self.env,
            capture_output=True,
        )

    def snapshot(self, name, when, windows, target=None):
        target = target or self.saved / f"{name}.json"
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(
            json.dumps(
                {
                    "version": 1,
                    "session": name,
                    "saved_at": when,
                    "windows": windows,
                }
            )
        )
        return target

    def window(self, index, name, panes):
        return {"index": index, "name": name, "layout": "x", "panes": panes}

    def run_declined(self, args, answer):
        # Declining preserves snapshots and history; diagnostics still append.
        before_files = {
            p: p.read_bytes() for p in self.saved.rglob("*")
            if p.is_file() and p.name not in {"trace.log", "trace.lock"}
        }
        before_live = self.tm(
            "list-panes",
            "-a",
            "-F",
            "#{session_name}:#{window_id}:#{pane_id}:#{pane_pid}:#{pane_current_path}",
        )
        result = subprocess.run(
            [str(SCRIPT.with_name("tload")), *args],
            input=answer,
            env=self.env,
            capture_output=True,
            text=True,
            timeout=10,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            before_files,
            {
                p: p.read_bytes() for p in self.saved.rglob("*")
                if p.is_file() and p.name not in {"trace.log", "trace.lock"}
            },
        )
        self.assertEqual(
            before_live,
            self.tm(
                "list-panes",
                "-a",
                "-F",
                "#{session_name}:#{window_id}:#{pane_id}:#{pane_pid}:#{pane_current_path}",
            ),
        )
        self.assertIn("Cancelled.", result.stdout)
        self.assertIn("Continue? [y/N] ", result.stdout)
        return result.stdout.split("Continue? [y/N] ")[0]

    def test_batch_preview_precedes_prompt_and_declining_preserves_state(self):
        alpha = self.snapshot(
            "alpha",
            "2026-12-01T01:00:00+00:00",
            [
                self.window(
                    2,
                    "editor-alpha",
                    [
                        {"index": 0, "cwd": str(self.home), "command": "nvim"},
                        {
                            "index": 3,
                            "cwd": str(self.home / "missing"),
                            "command": "codex",
                        },
                    ],
                ),
                self.window(
                    4,
                    "shell-alpha",
                    [{"index": 1, "cwd": str(self.home), "command": "python"}],
                ),
            ],
        )
        beta = self.snapshot(
            "beta",
            "2026-12-02T02:00:00+00:00",
            [
                self.window(
                    7,
                    "agent-beta",
                    [
                        {
                            "index": 5,
                            "cwd": str(self.saved),
                            "command": "node",
                            "argv": [
                                "node",
                                "/tmp/bob",
                                "chat",
                                "--resume",
                                "latest",
                                "--auto-approve",
                            ],
                        }
                    ],
                ),
            ],
        )
        output = self.run_declined(["alpha", "beta"], "n\n")
        for value in (
            str(alpha),
            str(beta),
            "2026-12-01T01:00:00+00:00",
            "2026-12-02T02:00:00+00:00",
            "Destination: alpha (replace existing session)",
            "Destination: beta (create new session)",
            "Window 2: editor-alpha",
            "Window 4: shell-alpha",
            "Window 7: agent-beta",
            f"Pane 0: cwd: {self.home}",
            f"Pane 3: cwd: {self.home / 'missing'}",
            f"Pane 1: cwd: {self.home}",
            f"Pane 5: cwd: {self.saved}",
            "Relaunch: nvim",
            "Relaunch: shell only",
            "Relaunch: bob chat --resume latest --auto-approve",
            f"MISSING cwd; fallback: {self.home}; shell only (command suppressed: codex)",
        ):
            self.assertIn(value, output)

    def test_all_aliases_restore_saved_targets_without_switching_attached_client(self):
        module = SCRIPT.parents[2] / "home/.shell.d/tmux.sh"
        env = {**self.env, "TMUX_BACKUP_SESSIONS": "0 1",
               "PATH": str(SCRIPT.parent) + os.pathsep + self.env["PATH"]}

        def shell(command, shell_name="bash"):
            return subprocess.run(
                [shell_name, *(["-O", "expand_aliases"] if shell_name == "bash" else []),
                 "-c", f"source {shlex.quote(str(module))}; eval {shlex.quote(command)}"],
                env=env, capture_output=True, text=True, timeout=10,
            )

        # Both shells load the same aliases.
        for shell_name in ("bash", "zsh"):
            if shutil.which(shell_name):
                result = shell("alias tsave-all; alias tload-all", shell_name)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("tsave --all", result.stdout)
                self.assertIn("tload --all --skip-missing", result.stdout)

        # Match the dotfiles tmux configuration's window indexing.
        self.tm("set-option", "-g", "base-index", "1")
        for name in ("0", "1"):
            self.tm("new-session", "-d", "-s", name, "-n", f"saved-{name}",
                    "-c", str(self.home), "/bin/sh")
        result = shell("tsave-all")
        self.assertEqual(result.returncode, 0, result.stderr)
        for name in ("0", "1"):
            self.assertEqual(json.loads((self.saved / f"{name}.json").read_text())["session"], name)
            self.tm("kill-session", "-t", f"={name}")

        master, slave = pty.openpty()
        self.addCleanup(os.close, master)
        client = subprocess.Popen(
            [self.tmux, "-S", str(self.socket), "attach-session", "-t", "=alpha"],
            env={**env, "TERM": "xterm"}, stdin=slave, stdout=slave, stderr=slave,
            start_new_session=True,
        )
        os.close(slave)
        self.addCleanup(client.wait, timeout=5)
        self.addCleanup(client.terminate)
        deadline = time.monotonic() + 5
        while not self.tm("list-clients", "-F", "#{session_name}").strip():
            self.assertIsNone(client.poll())
            self.assertLess(time.monotonic(), deadline)
            time.sleep(0.05)
        before = self.tm("list-panes", "-t", "=alpha", "-F", "#{pane_id}:#{pane_pid}")
        saved = {name: (self.saved / f"{name}.json").read_bytes() for name in ("0", "1")}
        for missing in ("0", "1", None, "both"):
            with self.subTest(missing=missing):
                for name, data in saved.items():
                    (self.saved / f"{name}.json").write_bytes(data)
                for name in (("0", "1") if missing == "both" else [missing] if missing else []):
                    (self.saved / f"{name}.json").unlink()
                result = shell("tload-all -y")
                self.assertEqual(result.returncode, 0, result.stderr)
                expected = {"0", "1"} - ({"0", "1"} if missing == "both" else {missing})
                for name in {"0", "1"} - expected:
                    self.assertIn(f"No saved snapshot for session {name}; skipping.", result.stderr)
                deadline = time.monotonic() + 10
                while True:
                    events = [json.loads(line) for line in (self.saved / "trace.log").read_text().splitlines()]
                    if expected:
                        invocation = result.stdout.split("invocation: ")[1].split()[0]
                        failures = [e for e in events if e["invocation"] == invocation
                                    and e["event"] == "process_failed"]
                        self.assertFalse(failures, failures)
                        completed = {e["session"] for e in events
                                     if e["invocation"] == invocation and e["event"] == "apply_complete"}
                        if completed == expected:
                            break
                    else:
                        self.assertNotIn("Restoring", result.stdout)
                        break
                    self.assertLess(time.monotonic(), deadline, events[-5:])
                    time.sleep(0.05)
                self.assertEqual(self.tm("list-clients", "-F", "#{session_name}").strip(), "alpha")
                self.assertEqual(before, self.tm("list-panes", "-t", "=alpha", "-F", "#{pane_id}:#{pane_pid}"))
                self.assertEqual(set(self.tm("list-sessions", "-F", "#{session_name}").split()), expected | {"alpha"})
                for name in expected:
                    self.assertEqual(self.tm("display-message", "-p", "-t", f"={name}:", "#{window_name}").strip(), f"saved-{name}")
                    self.assertEqual(self.tm("display-message", "-p", "-t", f"={name}:", "#{pane_current_path}").strip(), str(self.home))
                    self.tm("kill-session", "-t", f"={name}")

    def test_all_defaults_restore_from_stopped_server(self):
        # Save without a selection, including a name that must be URL-decoded.
        self.tm("new-session", "-d", "-s", "work space", "-n", "saved-work",
                "-c", str(self.home), "/bin/sh")
        result = subprocess.run(
            [str(SCRIPT.with_name("tsave")), "--all"],
            env=self.env, capture_output=True, text=True, timeout=10,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual({p.name for p in self.saved.glob("*.json")},
                         {"alpha.json", "work%20space.json"})
        self.tm("kill-server")
        for selection in (None, ""):
            with self.subTest(selection=selection):
                env = dict(self.env)
                if selection is not None:
                    env["TMUX_BACKUP_SESSIONS"] = selection
                result = subprocess.run(
                    [str(SCRIPT.with_name("tload")), "--all", "--skip-missing", "-y"],
                    env=env, capture_output=True, text=True, timeout=10,
                )
                self.assertEqual(result.returncode, 0, result.stderr)
                invocation = result.stdout.split("invocation: ")[1].split()[0]
                deadline = time.monotonic() + 10
                while True:
                    events = [json.loads(line) for line in (self.saved / "trace.log").read_text().splitlines()]
                    failures = [e for e in events if e["invocation"] == invocation
                                and e["event"] == "process_failed"]
                    self.assertFalse(failures, failures)
                    completed = {e["session"] for e in events if e["invocation"] == invocation
                                 and e["event"] == "apply_complete"}
                    if completed == {"alpha", "work space"}:
                        break
                    self.assertLess(time.monotonic(), deadline, events[-5:])
                    time.sleep(0.05)
                self.assertEqual(set(self.tm("list-sessions", "-F", "#{session_name}").splitlines()),
                                 {"alpha", "work space"})
                self.assertEqual(self.tm("list-clients"), "")
                self.assertEqual(self.tm("display-message", "-p", "-t", "=work space:0",
                                         "#{window_name}:#{pane_current_path}").strip(),
                                 f"saved-work:{self.home}")
                self.tm("kill-server")
        for saved in self.saved.glob("*.json"):
            saved.unlink()
        result = subprocess.run(
            [str(SCRIPT.with_name("tload")), "--all", "--skip-missing"],
            env=self.env, input="", capture_output=True, text=True, timeout=10,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("No saved sessions to restore.", result.stdout)
        stopped = subprocess.run(
            [self.tmux, "-S", str(self.socket), "list-sessions"],
            env=self.env, capture_output=True, text=True, timeout=5,
        )
        self.assertNotEqual(stopped.returncode, 0)

    def test_extra_argv_exact_matching_and_fallbacks(self):
        entries = [["tool", "serve", "--port", "3000"], ["tool", "watch"],
                   ["nvim", "project"], ["node", "/tmp/bob", "explicit"]]
        self.env["TLOAD_EXTRA_COMMANDS"] = "fallback"
        panes = [
            ("tool", entries[0]), ("tool", entries[1]), ("nvim", entries[2]),
            ("node", entries[3]),
            ("tool", ["/tmp/tool", "watch"]),
            ("tool", ["tool", "serve", "3000", "--port"]),
            ("tool", ["tool", "watch", "extra"]), ("tool", ["tool"]),
            ("tool", None), ("nvim", ["nvim", "other"]),
            ("node", ["node", "/tmp/bob", "other"]),
            ("fallback", ["fallback", "other"]),
        ]
        self.snapshot("alpha", "now", [self.window(1, "commands", [
            {"index": i, "cwd": str(self.home), "command": command, "argv": argv}
            for i, (command, argv) in enumerate(panes)
        ])])
        for extra in (json.dumps(entries), None, "", "[]"):
            with self.subTest(extra=extra):
                if extra is None:
                    self.env.pop("TLOAD_EXTRA_ARGV", None)
                else:
                    self.env["TLOAD_EXTRA_ARGV"] = extra
                output = self.run_declined(["alpha"], "n\n")
                relaunches = [line.strip() for line in output.splitlines()
                              if line.strip().startswith("Relaunch:")]
                expected = (["'tool' serve --port 3000", "'tool' watch", "'nvim' project",
                             "'node' /tmp/bob explicit"] if extra == json.dumps(entries)
                            else ["shell only", "shell only", "nvim", "bob"])
                expected += ["shell only"] * 5 + ["nvim", "bob", "shell only"]
                self.assertEqual(relaunches, [f"Relaunch: {value}" for value in expected])

    def test_invalid_extra_argv_fails_before_restore_or_apply_changes_sessions(self):
        self.snapshot("alpha", "now", [self.window(1, "shell", [
            {"index": 0, "cwd": str(self.home), "command": "sh"}
        ])])
        before = self.tm("list-panes", "-a", "-F", "#{session_id}:#{pane_id}:#{pane_pid}")
        for raw in ("[", "null", "{}", '"tool"', '["tool"]', '[[]]',
                    '[[""]]', '[["tool", 1]]', '[["tool", null]]',
                    '[["tool", "\\u0000"]]'):
            for action in ("restore", "apply"):
                with self.subTest(raw=raw, action=action):
                    result = subprocess.run(
                        [sys.executable, str(SCRIPT), action, "-y", "alpha"],
                        env={**self.env, "TLOAD_EXTRA_ARGV": raw},
                        capture_output=True, text=True, timeout=10,
                    )
                    self.assertEqual(result.returncode, 1, result.stderr)
                    self.assertIn("tmux-session: Invalid TLOAD_EXTRA_ARGV:", result.stderr)
                    self.assertNotIn("Restoring", result.stdout)
                    self.assertEqual(before, self.tm(
                        "list-panes", "-a", "-F", "#{session_id}:#{pane_id}:#{pane_pid}"
                    ))

    def test_extra_argv_reaches_worker_and_lazy_activation_as_literal_arguments(self):
        arguments = ["", "two words", "'quoted'", '"double"', "$(touch injected)",
                     "; touch injected", "*", "$HOME", "a\\b", "line\nbreak"]
        entries = [["tool", "serve", "--port", "3000"], ["tool", "watch"],
                   ["nvim", *arguments], ["if", *arguments]]
        self.env["TLOAD_EXTRA_ARGV"] = json.dumps(entries)
        recorder = self.home / "record.py"
        recorder.write_text(
            "import json, pathlib, sys\n"
            "pathlib.Path(sys.argv[1]).write_text(json.dumps(sys.argv[2:]))\n"
        )
        for name in {argv[0] for argv in entries}:
            executable = self.home / "bin" / name
            executable.write_text(
                f'#!/bin/sh\nexec {shlex.quote(sys.executable)} {shlex.quote(str(recorder))} '
                f'{shlex.quote(str(self.home))}/"$1".args "$0" "$@"\n'
            )
            executable.chmod(0o700)
        windows = []
        for i, argv in enumerate(entries, 1):
            window = self.window(i, argv[0], [
                {"index": 0, "cwd": str(self.home), "command": argv[0], "argv": argv}
            ])
            window.update(width=80, height=24, layout=self.tm(
                "display-message", "-p", "-t", "alpha:", "#{window_layout}"
            ).strip())
            windows.append(window)
        self.snapshot("extras", "now", windows)
        result = subprocess.run(
            [str(SCRIPT.with_name("tload")), "-y", "extras"],
            env=self.env, capture_output=True, text=True, timeout=10,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        deadline = time.monotonic() + 10
        while True:
            events = [json.loads(line) for line in (self.saved / "trace.log").read_text().splitlines()]
            if any(e["event"] in {"apply_complete", "process_failed"} for e in events):
                break
            self.assertLess(time.monotonic(), deadline, events)
            time.sleep(0.05)
        self.assertFalse(any(e["event"] == "process_failed" for e in events), events)
        staged = [e["relaunch"] for e in events if e["event"] == "restore_pane_staged"]
        for i, argv in enumerate(entries, 1):
            self.assertEqual(shlex.split(staged[i - 1]), argv)
            self.assertIn(f"Relaunch: {staged[i - 1]}", result.stdout)
            if i > 1:
                self.assertEqual(self.tm(
                    "show-options", "-p", "-v", "-t", f"extras:{i}.0", "@tload_command"
                ).rstrip("\n"), staged[i - 1])
                window_id = self.tm("display-message", "-p", "-t", f"extras:{i}", "#{window_id}").strip()
                subprocess.run(
                    [sys.executable, str(SCRIPT), "activate", window_id],
                    env={k: v for k, v in self.env.items() if k != "TLOAD_EXTRA_ARGV"},
                    capture_output=True, text=True, timeout=10, check=True,
                )
            marker = self.home / (argv[1] + ".args")
            deadline = time.monotonic() + 5
            while not marker.exists():
                self.assertLess(time.monotonic(), deadline, argv)
                time.sleep(0.05)
            self.assertEqual(json.loads(marker.read_text()),
                             [str(self.home / "bin" / argv[0]), *argv[1:]])
            marker.unlink()
        self.assertFalse((self.home / "injected").exists())

    def test_chosen_history_preview_uses_selected_snapshot(self):
        latest = [
            self.window(
                8,
                "latest-window",
                [{"index": 0, "cwd": str(self.home), "command": "claude"}],
            )
        ]
        older = [
            self.window(
                3,
                "chosen-window",
                [{"index": 2, "cwd": str(self.saved), "command": "vim"}],
            )
        ]
        self.snapshot("alpha", "2026-12-02T02:00:00+00:00", latest)
        self.snapshot(
            "alpha",
            "2026-12-02T02:00:00+00:00",
            latest,
            self.saved / "history/alpha/02.json",
        )
        chosen = self.snapshot(
            "alpha",
            "2026-12-01T01:00:00+00:00",
            older,
            self.saved / "history/alpha/01.json",
        )
        output = self.run_declined(["--backup", "alpha"], "2\nn\n")
        preview = output.split("Restore session alpha saved ", 1)[1]
        for value in (
            str(chosen),
            "2026-12-01T01:00:00+00:00",
            "Window 3: chosen-window",
            f"Pane 2: cwd: {self.saved}",
            "Relaunch: vim",
        ):
            self.assertIn(value, preview)
        self.assertNotIn("latest-window", preview)
        self.assertNotIn("Relaunch: claude", preview)


class BackupRestoreTests(unittest.TestCase):
    def make_backups(self, root, name, times):
        directory = root / "history" / name
        directory.mkdir(parents=True)
        for when in times:
            data = {
                "version": 1,
                "session": name,
                "saved_at": when,
                "windows": [
                    {
                        "index": 1,
                        "name": f"w{when[11:13]}",
                        "layout": "x",
                        "panes": [{"index": 0, "cwd": "/tmp"}],
                    }
                ],
            }
            text = json.dumps(data)
            (directory / f"{when}.json").write_text(text)
        (root / f"{name}.json").write_text(text)
        return directory

    def test_lists_newest_first_and_returns_choice(self):
        times = ["2026-10-27T01:00:00+00:00", "2026-10-27T02:00:00+00:00"]
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            directory = self.make_backups(root, "0", times)
            with (
                patch.object(tmux_session, "DIR", root),
                patch("builtins.input", return_value="2"),
                redirect_stdout(io.StringIO()) as out,
            ):
                chosen = tmux_session.choose_backup("0")
        self.assertEqual(chosen, directory / f"{times[0]}.json")
        lines = out.getvalue().splitlines()
        self.assertEqual(lines[0], "Backups of session 0:")
        self.assertIn("1 windows: w02  (same as the latest save)", lines[1])
        self.assertIn("1 windows: w01", lines[2])
        self.assertNotIn("same as", lines[2])

    def test_empty_answer_cancels_and_bad_answer_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self.make_backups(root, "0", ["2026-10-27T01:00:00+00:00"])
            with (
                patch.object(tmux_session, "DIR", root),
                redirect_stdout(io.StringIO()),
            ):
                with patch("builtins.input", return_value=""):
                    self.assertIsNone(tmux_session.choose_backup("0"))
                with (
                    patch("builtins.input", return_value="9"),
                    self.assertRaises(ValueError),
                ):
                    tmux_session.choose_backup("0")

    def test_no_backups_is_an_error(self):
        with (
            tempfile.TemporaryDirectory() as tmp,
            patch.object(tmux_session, "DIR", Path(tmp)),
        ):
            with self.assertRaises(ValueError):
                tmux_session.choose_backup("0")

    def test_restore_backup_hands_the_file_to_apply(self):
        times = ["2026-10-27T01:00:00+00:00", "2026-10-27T02:00:00+00:00"]
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            directory = self.make_backups(root, "0", times)
            with (
                patch.object(tmux_session, "DIR", root),
                patch.object(tmux_session, "current", return_value="0"),
                patch.object(tmux_session, "exists", return_value=True),
                patch.object(
                    tmux_session.sys, "argv", ["tmux-session", "restore", "--backup"]
                ),
                patch("builtins.input", side_effect=["2", "y"]),
                patch.object(tmux_session.subprocess, "Popen") as popen,
                redirect_stdout(io.StringIO()),
            ):
                popen.return_value.pid = 12345
                tmux_session.main()
        command = popen.call_args.args[0]
        self.assertEqual(
            command[2:], ["apply", "0", "--trace-id", tmux_session.TRACE_ID,
                          "--from", str(directory / f"{times[0]}.json")]
        )

    def test_apply_restores_from_the_given_file(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            directory = self.make_backups(root, "0", ["2026-10-27T01:00:00+00:00"])
            source = directory / "2026-10-27T01:00:00+00:00.json"
            with (
                patch.object(
                    tmux_session.sys,
                    "argv",
                    ["tmux-session", "apply", "0", "--from", str(source)],
                ),
                patch.object(tmux_session, "apply") as apply,
            ):
                tmux_session.main()
        apply.assert_called_once_with("0", source)

    def test_backup_is_only_for_restore(self):
        with patch.object(
            tmux_session.sys, "argv", ["tmux-session", "info", "0", "--backup"]
        ):
            with self.assertRaises(ValueError):
                tmux_session.main()


if __name__ == "__main__":
    unittest.main()
