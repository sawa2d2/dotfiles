"""Synthetic v4.9.11 CLI contract checks; these do not exercise macOS AX."""

import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "bin/app-read"
SNAPSHOT = "ps1_" + "a" * 32
SEE_ARGS = ["see", "--app", "Slack", "--tree", "--no-screenshot", "--fresh", "--json", "--no-remote"]
CLEAN_ARGS = ["clean", "--snapshot", SNAPSHOT, "--json", "--no-remote"]


class AppReadTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.fixture = {
            "success": True,
            "data": {
                "snapshot_id": SNAPSHOT, "snapshot_reusable": True,
                "application_name": "Slack", "window_title": "#general — Example",
                "semantic_scope": "exact_or_requested", "screenshot_raw": "",
                "ui_map": "/private/snapshot.json", "used_cache": False,
                # Separate rows intentionally cannot be joined into a message.
                "ui_elements": [
                    {"id": "e1", "role": "button", "label": "Alice", "bounds": {"x": 3}},
                    {"id": "e2", "role": "group", "ax_role": "AXGroup",
                     "label": "Bob, 12:34, #general", "value": "hello\nこんにちは",
                     "description": "message", "identifier": "action-secret",
                     "is_actionable": True, "bounds": {"x": 42}},
                    {"id": "e3", "role": "other", "value": "12:35"},
                ],
            },
        }
        self.env = dict(os.environ, PATH=f"{self.root}:{os.environ['PATH']}",
                        APP_READ_FIXTURE=str(self.root / "fixture.json"),
                        APP_READ_CALLS=str(self.root / "calls.jsonl"),
                        PEEKABOO_GAMEBRIDGE_MAX_MANIFEST_BYTES="123")
        fake = self.root / "peekaboo"
        fake.write_text(f"#!{sys.executable}\n" + '''import json, os, sys
from pathlib import Path
args = sys.argv[1:]
with open(os.environ['APP_READ_CALLS'], 'a') as file:
    file.write(json.dumps(args) + '\\n')
with open(os.environ['APP_READ_CALLS'] + '.env', 'a') as file:
    file.write(json.dumps(os.environ.get('PEEKABOO_GAMEBRIDGE_MAX_MANIFEST_BYTES')) + '\\n')
if args == ['--version']:
    print(os.environ.get('APP_READ_VERSION', 'Peekaboo 4.9.11 (main/test, built: test)'))
elif args[0] == 'clean':
    print(json.dumps({'success': True, 'data': {'snapshotsRemoved': 0 if os.environ.get('APP_READ_CLEAN_FAIL') else 1, 'dryRun': False}}))
else:
    sys.stdout.write(Path(os.environ['APP_READ_FIXTURE']).read_text())
    sys.exit(int(os.environ.get('APP_READ_EXIT', '0')))
''')
        fake.chmod(0o755)

    def run_cli(self, *args, system="Darwin"):
        self.root.joinpath("fixture.json").write_text(json.dumps(self.fixture, ensure_ascii=False))
        # Exercise the script's command interface in a new process, changing only
        # the OS probe. The Peekaboo subprocess is a PATH fixture, never real AX.
        bootstrap = ("import platform,runpy,sys; system=sys.argv.pop(1); platform.system=lambda: system; "
                     "sys.argv=sys.argv[1:]; runpy.run_path(sys.argv[0],run_name='__main__')")
        return subprocess.run([sys.executable, "-c", bootstrap, system, str(SCRIPT), *args],
                              env=self.env, capture_output=True, text=True)

    def calls(self):
        file = self.root / "calls.jsonl"
        return [json.loads(line) for line in file.read_text().splitlines()] if file.exists() else []

    def test_processed_fields_keep_each_element_together_without_inventing_relationships(self):
        result = self.run_cli("--json")
        self.assertEqual(result.returncode, 0, result.stderr)
        data = json.loads(result.stdout)
        self.assertEqual(data["elements"], [
            {"role": "button", "label": "Alice"},
            {"role": "group", "ax_role": "AXGroup", "label": "Bob, 12:34, #general",
             "value": "hello\nこんにちは", "description": "message"},
            {"role": "other", "value": "12:35"},
        ])
        self.assertIn("no ancestry", data["relationships"])
        self.assertNotIn("author", data)
        self.assertEqual(self.calls(), [["--version"], SEE_ARGS, CLEAN_ARGS])

    def test_default_plain_text_preserves_multiline_boundaries(self):
        result = self.run_cli()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("value: hello\n    こんにちは", result.stdout)
        self.assertNotIn('"elements"', result.stdout)
        self.assertNotIn("action-secret", result.stdout)
        self.assertNotIn("bounds", result.stdout)

    def test_raw_is_original_json_but_still_cleans(self):
        result = self.run_cli("--raw")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, self.root.joinpath("fixture.json").read_text())
        self.assertEqual(self.calls()[-1], CLEAN_ARGS)

    def test_generic_app_observation_disables_gamebridge_only_for_see(self):
        result = self.run_cli("Firestaff", "--json")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.calls()[1], ["see", "--app", "Firestaff", *SEE_ARGS[3:]])
        values = [json.loads(line) for line in (self.root / "calls.jsonl.env").read_text().splitlines()]
        self.assertEqual(values, ["123", "0", "123"])

    def test_leading_dash_app_is_rejected_even_after_separator(self):
        result = self.run_cli("--", "--web-focus")
        self.assertEqual(result.returncode, 2)
        self.assertEqual(self.calls(), [])

    def test_role_only_and_whitespace_rows_are_omitted(self):
        self.fixture["data"]["ui_elements"] += [
            {"role": "button", "ax_role": "AXButton", "role_description": "button"},
            {"role": "group", "label": " \n\t", "value": ""},
        ]
        result = self.run_cli("--json")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(json.loads(result.stdout)["elements"]), 3)

    def test_list_does_not_observe_or_clean(self):
        self.fixture["data"] = {"apps": [{"name": "Slack", "bundle_id": "com.tinyspeck.slackmacgap",
                                           "pid": 123, "is_active": False}], "warnings": []}
        result = self.run_cli("--list", "--json")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout)["apps"], [
            {"name": "Slack", "bundle_id": "com.tinyspeck.slackmacgap", "pid": 123}])
        self.assertEqual(self.calls(), [["--version"],
                         ["app", "list", "--include-hidden", "--json", "--no-remote"]])

    def test_partial_without_snapshot_and_empty_elements_are_explicit(self):
        self.fixture["data"].update(snapshot_id=None, snapshot_reusable=False,
                                    semantic_scope="application_partial", ui_elements=[])
        self.fixture["data"]["truncation"] = {"deadline_reached": True, "warning": "incomplete"}
        result = self.run_cli()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("application_partial", result.stdout)
        self.assertIn("Truncation:", result.stdout)
        self.assertIn("No accessible text", result.stdout)
        self.assertEqual(len(self.calls()), 2)

    def test_cleanup_failure_blocks_content_and_names_only_own_snapshot(self):
        self.env["APP_READ_CLEAN_FAIL"] = "1"
        result = self.run_cli("--raw")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout, "")
        self.assertIn(SNAPSHOT, result.stderr)
        self.assertEqual(self.calls()[-1], CLEAN_ARGS)

    def test_invalid_schema_still_cleans_known_snapshot(self):
        self.fixture["data"]["ui_elements"] = "bad schema"
        result = self.run_cli()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout, "")
        self.assertEqual(self.calls()[-1], CLEAN_ARGS)

    def test_invalid_snapshot_is_never_used_for_cleanup(self):
        self.fixture["data"]["snapshot_id"] = "../another-snapshot"
        result = self.run_cli()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(len(self.calls()), 2)

    def test_ax_permission_failure_is_reported_without_fallback(self):
        self.fixture = {"success": False, "error": {"code": "PERMISSION_DENIED"}}
        self.env["APP_READ_EXIT"] = "1"
        result = self.run_cli()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("PERMISSION_DENIED", result.stderr)
        self.assertEqual(len(self.calls()), 2)

    def test_wrong_version_refuses_observation(self):
        self.env["APP_READ_VERSION"] = "Peekaboo 4.9.110"
        result = self.run_cli()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.calls(), [["--version"]])

    def test_linux_does_not_invoke_peekaboo(self):
        result = self.run_cli(system="Linux")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("macOS only", result.stderr)
        self.assertEqual(self.calls(), [])

    def test_conflicting_options_do_not_invoke_peekaboo(self):
        for args in [("--json", "--raw"), ("Slack", "--list")]:
            result = self.run_cli(*args)
            self.assertEqual(result.returncode, 2)
        self.assertEqual(self.calls(), [])


if __name__ == "__main__":
    unittest.main()
