"""Exercise the real macOS binding script with a stateful yabai substitute."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "bindSpace.sh"
MOCK = r'''
import json, os, pathlib, subprocess, sys, time
path = pathlib.Path(os.environ["MOCK_STATE"])
state = json.loads(path.read_text())
args = sys.argv[1:]
spaces = state["spaces"]
def apply_focus(index):
    target = next(space for space in spaces if space["index"] == index)
    for space in spaces:
        space["has-focus"] = space is target
        if space["display"] == target["display"]:
            space["is-visible"] = space is target

if args[:3] == ["-m", "query", "--spaces"]:
    if "--display" not in args:
        state["queries"] = state.get("queries", 0) + 1
        if state.get("pending_target"):
            state["pending_queries"] -= 1
            if not state["pending_queries"]:
                apply_focus(state.pop("pending_target"))
        if state.get("change_at") == state["queries"]:
            if state.get("interruption"):
                for space in spaces:
                    space["has-focus"] = space["index"] == 2
            else:
                for space in spaces:
                    if space["index"] == 7:
                        space["display"] = 1
        path.write_text(json.dumps(state))
        if state.get("truncated"):
            print("[")
            sys.exit(0)
    if "--display" in args:
        spaces = [space for space in spaces if space["display"] == int(args[-1])]
    print(json.dumps(spaces))
elif args[:3] == ["-m", "query", "--displays"]:
    index = int(args[-1])
    if not any(space["display"] == index for space in spaces):
        sys.exit(1)
    print(json.dumps({"id": index + 40, "index": index}))
elif args[:3] == ["-m", "space", "--focus"]:
    index = int(args[-1])
    with open(os.environ["MOCK_FOCUS_LOG"], "a") as log:
        log.write(str(index) + "\n")
    if state.get("fail_focus"):
        sys.exit(1)
    if state.get("ignore_focus"):
        sys.exit(0)
    if state.get("defer_focus"):
        state["pending_target"] = index
        state["pending_queries"] = 3
    else:
        apply_focus(index)
    path.write_text(json.dumps(state))
    if state.get("reentrant"):
        # Multiple notifications must not delete/unlock the active lock.
        children = [subprocess.Popen(["/bin/bash", os.environ["MOCK_SCRIPT"]]) for _ in range(4)]
        for child in children:
            child.wait(timeout=3)
    if state.get("slow_focus"):
        time.sleep(0.1)
else:
    sys.exit(2)
'''


def space(index, display, visible=False, focused=False):
    return {"id": index + 100, "index": index, "display": display,
            "is-visible": visible, "has-focus": focused, "is-native-fullscreen": False}


@unittest.skipUnless(Path("/usr/bin/lockf").exists(), "macOS lockf is required")
class BindingScriptTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        self.config = self.root / "bindSpace.conf"
        self.state = self.root / "state.json"
        self.log = self.root / "focus.log"
        mock = self.root / "yabai"
        mock.write_text("#!" + sys.executable + "\n" + MOCK)
        mock.chmod(0o755)
        self.env = dict(os.environ, PATH=str(self.root) + os.pathsep + os.environ["PATH"],
                        SPACEBAR_BINDING_CONFIG=str(self.config),
                        SPACEBAR_BINDING_LOCK=str(self.root / "binding.lock"),
                        MOCK_STATE=str(self.state), MOCK_FOCUS_LOG=str(self.log), MOCK_SCRIPT=str(SCRIPT))
        self.configure()

    def configure(self, binding="1,7", spaces=None, **options):
        self.config.write_text('binded_space="' + binding + '"\n')
        self.state.write_text(json.dumps(dict(spaces=spaces or [space(1, 1, True, True), space(2, 1), space(6, 2, True), space(7, 2)], **options)))

    def run_script(self):
        result = subprocess.run(["/bin/bash", str(SCRIPT)], env=self.env, text=True, capture_output=True, timeout=10)
        self.assertEqual(result.returncode, 0, result.stderr)
        return [int(line) for line in self.log.read_text().splitlines()] if self.log.exists() else []

    def test_pair_focuses_partner_then_returns_and_delayed_events_are_noops(self):
        self.assertEqual(self.run_script(), [7, 1])
        self.assertEqual(self.run_script(), [7, 1])
        self.assertTrue(next(s for s in json.loads(self.state.read_text())["spaces"] if s["index"] == 1)["has-focus"])

    def test_reentrant_notifications_do_not_release_another_invocations_lock(self):
        self.configure(reentrant=True, slow_focus=True)
        self.assertEqual(self.run_script(), [7, 1])
        self.assertEqual(self.run_script(), [7, 1])

    def test_same_monitor_after_unplug_is_paused(self):
        self.configure(spaces=[space(1, 1, True, True), space(7, 1)])
        self.assertEqual(self.run_script(), [])

    def test_missing_fullscreen_or_overlapping_members_are_paused(self):
        fullscreen = space(7, 2)
        fullscreen["is-native-fullscreen"] = True
        cases = [("1,9", None), ("1,7;2,7", None), ("1,7;1,6", None),
                 ("1,7,6", None), ("1,7", [space(1, 1, True, True), fullscreen])]
        for binding, spaces in cases:
            with self.subTest(binding=binding, spaces=spaces):
                self.configure(binding, spaces=spaces)
                self.assertEqual(self.run_script(), [])

    def test_topology_change_before_first_focus_aborts(self):
        self.configure(change_at=2)
        self.assertEqual(self.run_script(), [])

    def test_topology_change_after_partner_focus_does_not_restore_old_index(self):
        self.configure(change_at=3)
        self.assertEqual(self.run_script(), [7])

    def test_user_focus_change_during_binding_is_respected(self):
        self.configure(change_at=3, interruption=True)
        self.assertEqual(self.run_script(), [7])

    def test_visible_partner_and_empty_config_issue_no_focus(self):
        self.configure(spaces=[space(1, 1, True, True), space(7, 2, True)])
        self.assertEqual(self.run_script(), [])
        self.configure("")
        self.assertEqual(self.run_script(), [])

    def test_legacy_three_monitor_group_is_bounded(self):
        self.configure("1,7,9", spaces=[space(1, 1, True, True), space(7, 2), space(9, 3)])
        self.assertEqual(self.run_script(), [7, 9, 1])
        self.assertEqual(self.run_script(), [7, 9, 1])

    def test_truncated_yabai_query_uses_per_display_fallback(self):
        self.configure(truncated=True)
        self.assertEqual(self.run_script(), [7, 1])

    def test_malformed_config_is_not_executed(self):
        marker = self.root / "should-not-exist"
        self.config.write_text('binded_space="1,7"\nbinded_space="$(touch ' + str(marker) + ')"\n')
        self.assertEqual(self.run_script(), [])
        self.assertFalse(marker.exists())

    def test_failed_focus_is_not_retried(self):
        self.configure(fail_focus=True)
        self.assertEqual(self.run_script(), [7])

    def test_delayed_focus_is_awaited_without_repeating_command(self):
        self.configure(defer_focus=True)
        self.assertEqual(self.run_script(), [7, 1])

    def test_success_without_effect_stops_after_bounded_state_polling(self):
        self.configure(ignore_focus=True)
        self.assertEqual(self.run_script(), [7])
        self.assertLessEqual(json.loads(self.state.read_text())["queries"], 22)


if __name__ == "__main__":
    unittest.main()
