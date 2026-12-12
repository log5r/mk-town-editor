"""Exercise the agent log wrapper with a local command and formatter."""

from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


class RunLoggedTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name) / "project with spaces"
        tools = self.root / "Tools"
        tools.mkdir(parents=True)
        self.script = tools / "run-logged.sh"
        shutil.copyfile(Path(__file__).with_name(self.script.name), self.script)
        self.formatter = tools / "xcsift"

    def run_command(self, kind, command_status=0, formatter_status=None):
        if formatter_status is not None:
            self.formatter.write_text(
                '#!/bin/bash\n'
                'echo "formatted $*"\n'
                'cat >/dev/null\n'
                f'exit {formatter_status}\n')
            self.formatter.chmod(0o755)
        result = subprocess.run(
            ["/bin/bash", str(self.script), kind, "/bin/bash", "-c",
             'echo "$1"; echo "stderr" >&2; exit "$2"', "fixture", "two words", str(command_status)],
            cwd=self.root.parent, env={"PATH": f"{self.formatter.parent}:/usr/bin:/bin"},
            capture_output=True, text=True)
        status = formatter_status or command_status
        self.assertEqual(result.returncode, status, result.stderr)
        self.assertIn(f"Exit code: {status}\n", result.stdout)
        log = self.root / result.stdout.split("Full log: ")[-1].strip()
        self.assertEqual(log.parent, self.root / ".build-logs")
        self.assertTrue(log.name.startswith(kind + "-"))
        self.assertEqual(log.read_text(), "two words\nstderr\n")
        self.assertNotIn("two words", result.stdout + result.stderr)
        self.assertNotIn("stderr", result.stdout + result.stderr)
        if formatter_status is None:
            self.assertIn("xcsift", result.stderr)
        else:
            self.assertIn("formatted -f toon -w", result.stdout)
        return log

    def test_each_run_keeps_its_own_log_and_propagates_command_failure(self):
        first = self.run_command("test", formatter_status=0)
        second = self.run_command("test", command_status=23, formatter_status=0)
        self.assertNotEqual(first, second)
        self.assertTrue(first.exists())

    def test_formatter_failure_is_reported(self):
        self.run_command("build", formatter_status=31)

    def test_missing_formatter_preserves_output_and_exit_status(self):
        self.run_command("test", command_status=17)
