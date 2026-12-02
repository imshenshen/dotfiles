"""Verify skhd routing, the old-app fallback, and literal argument handling."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / "spacebar-focus.sh"


class FocusRoutingTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        self.log = self.root / "arguments.json"
        self.binary = self.root / "SpaceBar.app/Contents/MacOS/SpaceBar"
        self.marker = self.root / "SpaceBar.app/Contents/Resources/focus-protocol-v1"
        self.binary.parent.mkdir(parents=True)
        self.marker.parent.mkdir(parents=True)
        code = "#!" + sys.executable + "\nimport json,os,sys\nopen(os.environ['ARGUMENT_LOG'],'w').write(json.dumps(sys.argv[1:]))\n"
        self.binary.write_text(code)
        self.binary.chmod(0o755)
        yabai = self.root / "yabai"
        yabai.write_text(code)
        yabai.chmod(0o755)
        self.env = dict(os.environ, SPACEBAR_EXECUTABLE=str(self.binary), ARGUMENT_LOG=str(self.log),
                        PATH=str(self.root) + os.pathsep + os.environ["PATH"])

    def run_script(self, *arguments):
        subprocess.run(["/bin/bash", str(SCRIPT), *arguments], env=self.env, check=True, timeout=5)
        return json.loads(self.log.read_text())

    def test_new_helper_gets_focus_display_and_window_requests(self):
        self.marker.touch()
        self.assertEqual(self.run_script("3"), ["--focus", "3"])
        self.assertEqual(self.run_script("recent"), ["--focus", "recent"])
        self.assertEqual(self.run_script("--display", "prev"), ["--focus-display", "prev"])
        self.assertEqual(self.run_script("--move-window", "9"), ["--move-window", "9"])

    def test_old_or_missing_app_preserves_original_yabai_actions(self):
        self.assertEqual(self.run_script("3"), ["-m", "space", "--focus", "3"])
        self.assertEqual(self.run_script("--display", "next"), ["-m", "display", "--focus", "next"])
        self.assertEqual(self.run_script("--move-window", "9"), ["-m", "window", "--space", "9", "--focus"])
        self.binary.unlink()
        self.assertEqual(self.run_script("recent"), ["-m", "space", "--focus", "recent"])

    def test_selector_is_never_evaluated_as_shell(self):
        marker = self.root / "must-not-exist"
        selector = "$(touch " + str(marker) + ")"
        self.assertEqual(self.run_script(selector), ["-m", "space", "--focus", selector])
        self.assertFalse(marker.exists())


if __name__ == "__main__":
    unittest.main()
