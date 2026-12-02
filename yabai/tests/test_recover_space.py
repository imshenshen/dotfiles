import copy
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest

SPEC = importlib.util.spec_from_file_location("recover_space", Path(__file__).resolve().parents[1] / "recoverSpace.py")
recovery = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(recovery)


def space(identity, index, label="", uuid=None, display=1, fullscreen=False):
    return {"id": identity, "index": index, "display": display, "uuid": uuid or "uuid-" + str(identity),
            "label": label, "is-native-fullscreen": fullscreen}


class FakeYabai:
    def __init__(self, spaces):
        self.state = ([{"id": 20, "uuid": "monitor", "index": 1}], spaces)
        self.commands = []
        self.reads = 0
        self.on_query = None

    def snapshot(self):
        self.reads += 1
        if self.on_query:
            self.on_query(self)
        return copy.deepcopy(self.state)

    def command(self, *arguments):
        # Restoring names is the only allowed mutation. Any focus, move, create
        # or destroy command is a failure, including on a temporary single screen.
        assert arguments[0] == "space" and arguments[2] == "--label", arguments
        self.commands.append(arguments)
        target = next(s for s in self.state[1] if s["index"] == arguments[1])
        target["label"] = arguments[3] if len(arguments) > 3 else ""


class RecoveryTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.store = recovery.NameStore(Path(directory.name) / "names.json")

    def test_restart_restores_names_by_uuid_after_reordering(self):
        self.store.capture([space(1, 1, "Alpha"), space(2, 2, "Beta")])
        client = FakeYabai([space(2, 1), space(1, 2)])
        self.assertEqual(recovery.recover(client, self.store, client.snapshot()), {"restored": 2})
        self.assertEqual([s["label"] for s in client.state[1]], ["Beta", "Alpha"])

    def test_regenerated_defaults_cannot_erase_custom_names(self):
        self.store.capture([space(1, 1, "Alpha")])
        client = FakeYabai([space(1, 1, "🌈 Main")])
        recovery.recover(client, self.store, client.snapshot())
        self.assertEqual(client.state[1][0]["label"], "Alpha")
        self.assertEqual(self.store.load()["names"]["uuid:UUID-1"], "Alpha")

    def test_external_custom_rename_and_fullscreen_are_preserved(self):
        self.store.capture([space(1, 1, "Old")])
        client = FakeYabai([space(1, 1, "New"), space(2, 2, fullscreen=True)])
        recovery.recover(client, self.store, client.snapshot())
        self.assertEqual(client.commands, [])
        self.assertEqual(self.store.load()["names"]["uuid:UUID-1"], "New")

    def test_topology_change_aborts_without_using_an_old_index(self):
        self.store.capture([space(1, 1, "Alpha")])
        client = FakeYabai([space(1, 1)])
        initial = client.snapshot()
        client.state[1][0]["index"] = 2
        self.assertIn("aborted", recovery.recover(client, self.store, initial))
        self.assertEqual(client.commands, [])

    def test_new_uuid_at_same_index_never_inherits_old_custom_name(self):
        self.store.capture([space(1, 1, "Alpha")])
        client = FakeYabai([space(2, 1)])
        recovery.recover(client, self.store, client.snapshot())
        self.assertEqual(client.state[1][0]["label"], "🌈 Main")

    def test_label_collision_is_skipped_without_stealing_another_label(self):
        self.store.capture([space(1, 1, "Alpha")])
        client = FakeYabai([space(1, 1), space(2, 2, "Alpha")])
        recovery.recover(client, self.store, client.snapshot())
        self.assertEqual(client.commands, [])

    def test_wrong_default_labels_can_swap_back_without_focus_or_moves(self):
        self.store.capture([space(1, 1, "🎸 Media"), space(2, 2, "🏖 Free8")])
        client = FakeYabai([space(1, 1, "🏖 Free8"), space(2, 2, "🎸 Media")])
        recovery.recover(client, self.store, client.snapshot())
        self.assertEqual([s["label"] for s in client.state[1]], ["🎸 Media", "🏖 Free8"])
        self.assertEqual(len(client.commands), 3)

    def test_nine_spaces_temporarily_on_one_monitor_are_never_destroyed_or_moved(self):
        client = FakeYabai([space(i, i, "Name " + str(i)) for i in range(1, 10)])
        before = recovery.topology(client.snapshot())
        recovery.recover(client, self.store, client.snapshot())
        self.assertEqual(recovery.topology(client.snapshot()), before)
        self.assertEqual(client.commands, [])

    def test_unstable_topology_times_out_without_mutations(self):
        client = FakeYabai([space(1, 1)])
        client.on_query = lambda fake: fake.state[0][0].update(id=fake.reads)
        now = [0]
        def sleep(seconds):
            now[0] += seconds
        with self.assertRaises(TimeoutError):
            recovery.stable_snapshot(client, stable_seconds=1, timeout=2, clock=lambda: now[0], sleep=sleep)
        self.assertEqual(client.commands, [])

    def test_stability_requires_a_full_quiet_period_after_last_change(self):
        client = FakeYabai([space(1, 1)])
        client.on_query = lambda fake: fake.state[0][0].update(id=21 if fake.reads <= 3 else 22)
        now = [0]
        def sleep(seconds):
            now[0] += seconds
        result = recovery.stable_snapshot(client, stable_seconds=1, timeout=3, clock=lambda: now[0], sleep=sleep)
        self.assertEqual(result[0][0]["id"], 22)
        self.assertGreaterEqual(now[0], 1.75)

    def test_corrupt_archive_is_not_replaced_by_defaults(self):
        self.store.path.write_text('{"version":9,"names":{}}')
        with self.assertRaises(ValueError):
            self.store.capture([space(1, 1, "🌈 Main")])
        self.assertEqual(json.loads(self.store.path.read_text())["version"], 9)

    def test_legacy_id_names_migrate_to_uuid_before_restore(self):
        self.store.path.write_text(json.dumps({"version": 1, "names": {"id:1": "Alpha", "uuid:UUID-1": "🌈 Main"}}))
        for label in ["🌈 Main", ""]:
            self.store.path.write_text(json.dumps({"version": 1, "names": {"id:1": "Alpha", "uuid:UUID-1": "🌈 Main"}}))
            client = FakeYabai([space(1, 1, label)])
            recovery.recover(client, self.store, client.snapshot())
            self.assertEqual(client.state[1][0]["label"], "Alpha")
            self.assertEqual(self.store.load()["names"], {"uuid:UUID-1": "Alpha"})

    def test_literal_shell_characters_are_passed_as_one_label_argument(self):
        name = "$(touch /tmp/never) ' \" ;"
        self.store.capture([space(1, 1, name)])
        client = FakeYabai([space(1, 1)])
        recovery.recover(client, self.store, client.snapshot())
        self.assertEqual(client.commands, [("space", 1, "--label", name)])


if __name__ == "__main__":
    unittest.main()
