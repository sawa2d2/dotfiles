"""CLI tests using only temporary notes, home, workspace, and command paths."""

import json
import os
import subprocess
import sys
import tempfile
import unittest
from datetime import date
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "bin" / "plan"


class PlanTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.plan = self.root / "notes" / "plan.md"
        self.done = self.root / "archive" / "done.md"
        self.env = {
            **os.environ,
            "HOME": str(self.root),
            "PLAN_FILE": str(self.plan),
            "DONE_FILE": str(self.done),
            "EDITOR": "",
        }
        self.env.pop("AGENT_CONFIG_DELEGATE_WORKSPACE", None)
        self.commands = self.root / "bin"
        self.commands.mkdir()
        self.env["PATH"] = str(self.commands)
        self.arguments = self.root / "arguments.json"

    def stub_agent_task(self, status=0):
        command = self.commands / "agent-task"
        command.write_text(
            f"#!{sys.executable}\n"
            "import json, os, pathlib, sys\n"
            f"pathlib.Path({str(self.arguments)!r}).write_text(json.dumps(\n"
            "    [sys.argv[1:], os.environ.get('AGENT_CONFIG_DELEGATE_WORKSPACE')]))\n"
            f"sys.exit({status})\n",
            encoding="utf-8",
        )
        command.chmod(0o755)

    def run_plan(self, *args, expected=0):
        result = subprocess.run(
            [sys.executable, str(SCRIPT), *args],
            env=self.env,
            cwd=self.root,
            text=True,
            capture_output=True,
        )
        self.assertEqual(result.returncode, expected, result.stderr)
        return result

    def seed(self, content):
        self.plan.parent.mkdir(parents=True, exist_ok=True)
        self.plan.write_text(content, encoding="utf-8")

    def test_default_show_and_path(self):
        self.env["AGENT_CONFIG_DELEGATE_WORKSPACE"] = str(self.root / "other workspace")
        self.seed("# Plan\n\n## Next\n- [ ] Read 日本語\n")
        for args in ((), ("show",)):
            self.assertEqual(self.run_plan(*args).stdout, self.plan.read_text())
        self.assertEqual(self.run_plan("path").stdout, f"{self.plan}\n")

    def test_default_paths_use_temporary_home(self):
        del self.env["PLAN_FILE"]
        del self.env["DONE_FILE"]
        self.run_plan("add", "First")
        default_plan = self.root / "cockpit-workspace" / "plan.md"
        self.assertEqual(self.run_plan("path").stdout, f"{default_plan}\n")
        self.assertEqual(self.run_plan().stdout, "## Next\n- [ ] First\n")
        self.run_plan("done", "First")
        self.assertEqual(
            (self.root / "e" / "done.md").read_text(),
            f"- [x] {date.today().isoformat()}: First\n",
        )

    def test_add_creates_file_and_missing_heading(self):
        self.run_plan("add", "First")
        self.assertEqual(self.plan.read_text(), "## Next\n- [ ] First\n")
        self.seed("# Existing\n\n## Later\nKeep this")
        self.run_plan("add", "Second")
        self.assertEqual(
            self.plan.read_text(),
            "# Existing\n\n## Later\nKeep this\n## Next\n- [ ] Second\n",
        )

    def test_add_at_section_end_preserves_other_content(self):
        before = "# Plan\n\n## Next\n- [ ] Existing\n### Details\nKeep\n\n"
        after = "## Later\n- [ ] Future\n"
        self.seed(before + after)
        self.run_plan("add", "New task")
        self.assertEqual(self.plan.read_text(), before + "- [ ] New task\n" + after)

    def test_add_at_eof_without_newline(self):
        self.seed("## Next\n- [ ] Existing")
        self.run_plan("add", "New")
        self.assertEqual(self.plan.read_text(), "## Next\n- [ ] Existing\n- [ ] New\n")

    def test_done_exact_match_first_duplicate_and_local_date(self):
        self.seed(
            "## Next\n- [ ] Task extra\n- [ ] Task\nKeep\n- [ ] Task\n- [x] Task\n"
        )
        self.done.parent.mkdir()
        self.done.write_text("Earlier entry", encoding="utf-8")
        before = date.today().isoformat()
        self.run_plan("done", "Task")
        after = date.today().isoformat()
        self.assertEqual(
            self.plan.read_text(),
            "## Next\n- [ ] Task extra\nKeep\n- [ ] Task\n- [x] Task\n",
        )
        self.assertIn(
            self.done.read_text(),
            [f"Earlier entry\n- [x] {day}: Task\n" for day in (before, after)],
        )

    def test_done_nonmatch_preserves_both_files(self):
        content = "## Next\n- [ ] Task extra\n- [ ] Task \n- [x] Task\n"
        self.seed(content)
        for existing_archive in (False, True):
            with self.subTest(existing_archive=existing_archive):
                if existing_archive:
                    self.done.parent.mkdir()
                    self.done.write_text("Keep\n", encoding="utf-8")
                result = self.run_plan("done", "Task", expected=1)
                self.assertIn("task not found: Task", result.stderr)
                self.assertEqual(self.plan.read_text(), content)
                if existing_archive:
                    self.assertEqual(self.done.read_text(), "Keep\n")
                else:
                    self.assertFalse(self.done.exists())

    def test_done_preserves_other_line_endings(self):
        self.plan.parent.mkdir()
        self.plan.write_bytes(b"# Plan\r\n- [ ] Task\r\nKeep\r\n")
        self.run_plan("done", "Task")
        self.assertEqual(self.plan.read_bytes(), b"# Plan\r\nKeep\r\n")

    def test_workspace_override_for_non_edit_commands(self):
        del self.env["PLAN_FILE"]
        workspace = self.root / "custom workspace"
        self.env["AGENT_CONFIG_DELEGATE_WORKSPACE"] = str(workspace)
        self.run_plan("add", "First")
        self.assertEqual(self.run_plan("path").stdout, f"{workspace / 'plan.md'}\n")
        self.assertEqual(self.run_plan("show").stdout, "## Next\n- [ ] First\n")
        self.run_plan("done", "First")
        self.assertEqual(
            self.done.read_text(), f"- [x] {date.today().isoformat()}: First\n"
        )

    def test_edit_dispatches_argv_and_propagates_exit_status(self):
        del self.env["PLAN_FILE"]
        self.stub_agent_task(status=7)
        for workspace in (None, str(self.root / "workspace $(touch marker); $HOME")):
            with self.subTest(workspace=workspace):
                if workspace is not None:
                    self.env["AGENT_CONFIG_DELEGATE_WORKSPACE"] = workspace
                self.run_plan("edit", expected=7)
                self.assertEqual(
                    json.loads(self.arguments.read_text()), [["edit"], workspace]
                )
        self.assertFalse((self.root / "marker").exists())
        self.assertFalse((self.root / "cockpit-workspace").exists())

    def test_edit_rejects_different_plan_file_without_dispatch(self):
        self.stub_agent_task()
        self.seed("Keep\n")
        result = self.run_plan("edit", expected=1)
        self.assertIn("PLAN_FILE", result.stderr)
        self.assertIn("differs from cockpit plan", result.stderr)
        self.assertIn(str(self.root / "cockpit-workspace" / "plan.md"), result.stderr)
        self.env["AGENT_CONFIG_DELEGATE_WORKSPACE"] = str(self.root / "other workspace")
        result = self.run_plan("edit", expected=1)
        self.assertIn(str(self.root / "other workspace" / "plan.md"), result.stderr)
        self.assertFalse(self.arguments.exists())
        self.assertEqual(self.plan.read_text(), "Keep\n")

    def test_edit_accepts_matching_plan_and_resolved_symlink(self):
        self.stub_agent_task()
        self.seed("Keep\n")
        for workspace in (
            self.root / "cockpit-workspace",
            self.root / "custom workspace",
        ):
            workspace.mkdir()
            cockpit_plan = workspace / "plan.md"
            cockpit_plan.symlink_to(self.plan)
            self.env["AGENT_CONFIG_DELEGATE_WORKSPACE"] = str(workspace)
            for plan in (self.plan, cockpit_plan):
                self.env["PLAN_FILE"] = str(plan)
                self.run_plan("edit")
                self.assertEqual(
                    json.loads(self.arguments.read_text()), [["edit"], str(workspace)]
                )
        self.assertEqual(self.plan.read_text(), "Keep\n")

    def test_missing_agent_task_and_help(self):
        del self.env["PLAN_FILE"]
        self.assertIn(
            "agent-task command not found", self.run_plan("edit", expected=1).stderr
        )
        for flag in ("-h", "--help"):
            help_text = self.run_plan(flag).stdout
            self.assertIn("plan [COMMAND]", help_text)
            self.assertIn("first duplicate", help_text)
            self.assertIn("AGENT_CONFIG_DELEGATE_WORKSPACE", help_text)
            self.assertIn("ln -s", help_text)
        self.assertFalse(self.plan.exists())
        self.assertFalse(self.done.exists())


if __name__ == "__main__":
    unittest.main()
