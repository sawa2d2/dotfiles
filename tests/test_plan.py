"""Launcher tests using only a temporary HOME and managed command."""

import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "bin" / "plan"


class PlanTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="plan home ")
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.managed_plan = self.root / ".local" / "bin" / "plan"
        self.managed_plan.parent.mkdir(parents=True)
        self.env = {
            **os.environ,
            "HOME": str(self.root),
            "PATH": f"{SCRIPT.parent}:/usr/bin:/bin",
            "PLAN_FILE": str(self.root / "notes" / "plan.md"),
            "DONE_FILE": str(self.root / "archive" / "done.md"),
            "AGENT_CONFIG_DELEGATE_WORKSPACE": str(self.root / "workspace $HOME;"),
        }

    def stub_managed_plan(self, status=0):
        self.managed_plan.write_text(
            f"#!{sys.executable}\n"
            "import json, os, sys\n"
            "print(json.dumps([sys.argv[1:], os.getcwd(), {\n"
            "    key: os.environ[key] for key in (\n"
            "        'HOME', 'PATH', 'PLAN_FILE', 'DONE_FILE',\n"
            "        'AGENT_CONFIG_DELEGATE_WORKSPACE')}]))\n"
            "print('managed stderr', file=sys.stderr)\n"
            f"sys.exit({status})\n",
            encoding="utf-8",
        )
        self.managed_plan.chmod(0o755)

    def run_plan(self, *args, expected=0):
        result = subprocess.run(
            [str(SCRIPT), *args],
            env=self.env,
            cwd=self.root,
            text=True,
            capture_output=True,
            timeout=5,
        )
        self.assertEqual(result.returncode, expected, result.stderr)
        return result

    def test_forwards_bare_invocation_arguments_environment_and_exit_status(self):
        self.stub_managed_plan(status=7)
        for args in ((), ("add", "日本語 $(touch marker); $HOME", "", "--help")):
            with self.subTest(args=args):
                result = self.run_plan(*args, expected=7)
                self.assertEqual(
                    json.loads(result.stdout),
                    [list(args), str(self.root), {
                        key: self.env[key] for key in (
                            "HOME", "PATH", "PLAN_FILE", "DONE_FILE",
                            "AGENT_CONFIG_DELEGATE_WORKSPACE")
                    }],
                )
                self.assertEqual(result.stderr, "managed stderr\n")
        self.assertFalse((self.root / "marker").exists())

    def test_forwards_success(self):
        self.stub_managed_plan()
        self.run_plan("path")

    def test_missing_managed_installation(self):
        for state in ("absent", "dangling", "nonexecutable"):
            with self.subTest(state=state):
                if state == "dangling":
                    self.managed_plan.symlink_to(self.root / "missing")
                elif state == "nonexecutable":
                    self.managed_plan.unlink()
                    self.managed_plan.write_text("not executable\n")
                result = self.run_plan(expected=127)
                self.assertEqual(result.stdout, "")
                self.assertIn(str(self.managed_plan), result.stderr)
                self.assertIn("install or reinstall agent-config", result.stderr)
                self.assertIn("persistent checkout with ./install", result.stderr)


if __name__ == "__main__":
    unittest.main()
