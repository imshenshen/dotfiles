import copy
import importlib.util
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
SPEC = importlib.util.spec_from_file_location("guardian", ROOT / "spaceGuardian.py")
guardian = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(guardian)


def space(identity, index, label, display=1):
    return {"id": identity, "uuid": "UUID-" + str(identity), "index": index, "label": label, "display": display, "is-native-fullscreen": False}


def window(identity, index, app="京ME", **extra):
    return dict({"id": identity, "pid": 1000 + identity, "app": app, "space": index, "display": 1, "role": "AXWindow", "subrole": "AXStandardWindow", "is-native-fullscreen": False, "is-sticky": False, "is-minimized": False}, **extra)


class Log:
    def __init__(self):
        self.records = []
    def write(self, event, **fields):
        self.records.append((event, fields))


class Client:
    def __init__(self):
        self.displays = [{"id": 1, "uuid": "MAIN", "index": 1}]
        self.spaces = [space(i, i, "Space " + str(i)) for i in range(1, 9)]
        self.current_windows = [window(10, 1)]
        self.rules = []
        self.commands = []
        self.no_create = False
        self.no_window_move = False
        self.no_destroy = False
        self.destroy_allowed = set()
        self.next_created_id = 100
    def snapshot(self):
        displays, spaces = copy.deepcopy((self.displays, self.spaces))
        for desktop in spaces:
            desktop["windows"] = sorted(set(desktop.get("windows", [])) | {w["id"] for w in self.current_windows if w["space"] == desktop["index"]})
        return displays, spaces
    def command(self, *args):
        if args[:2] == ("query", "--windows"):
            return json.dumps(self.current_windows)
        if args == ("rule", "--list"):
            return json.dumps(self.rules)
        # Focus is never allowed; destruction is restricted below to an empty,
        # inactive desktop that the fake itself witnessed the guardian create.
        assert "--focus" not in args, args
        self.commands.append(args)
        if args[:2] == ("space", "--create"):
            if not self.no_create:
                identity = self.next_created_id
                self.next_created_id += 1
                self.spaces.append(space(identity, len(self.spaces) + 1, "", args[2]))
                self.destroy_allowed.add(identity)
        elif args[:2] == ("space", "--destroy"):
            desktop = next(s for s in self.spaces if s["index"] == args[2] or s["label"] == args[2])
            assert desktop["id"] in self.destroy_allowed, args
            assert not desktop.get("has-focus") and not desktop.get("is-visible") and not desktop.get("is-native-fullscreen"), desktop
            assert not desktop.get("windows") and not any(w["space"] == desktop["index"] for w in self.current_windows), desktop
            if not self.no_destroy:
                old = {s["index"]: s["id"] for s in self.spaces}
                self.spaces.remove(desktop)
                for index, s in enumerate(self.spaces, 1):
                    s["index"] = index
                for w in self.current_windows:
                    w["space"] = next(s["index"] for s in self.spaces if s["id"] == old[w["space"]])
        elif args[0] == "space" and args[2] == "--label":
            next(s for s in self.spaces if s["index"] == args[1] or s["label"] == args[1])["label"] = args[3]
        elif args[0] == "space" and args[2] == "--move":
            item = next(s for s in self.spaces if s["index"] == args[1])
            self.spaces.remove(item)
            self.spaces.insert(args[3] - 1, item)
            old_indices = {s["id"]: s["index"] for s in self.spaces}
            for index, s in enumerate(self.spaces, 1):
                for w in self.current_windows:
                    if w["space"] == old_indices[s["id"]]:
                        w["space"] = -s["id"]
                s["index"] = index
            for w in self.current_windows:
                if w["space"] < 0:
                    w["space"] = next(s["index"] for s in self.spaces if s["id"] == -w["space"])
        elif args[0] == "window" and args[2] == "--space":
            if not self.no_window_move:
                next(w for w in self.current_windows if w["id"] == args[1])["space"] = args[3]
        elif args[0] == "space" and args[2] == "--display":
            target = next(s for s in self.spaces if s["index"] == args[1])
            target["display"] = args[3]
            self.spaces.sort(key=lambda s: s["display"])
            old = {s["id"]: s["index"] for s in self.spaces}
            for i, s in enumerate(self.spaces, 1):
                for w in self.current_windows:
                    if w["space"] == old[s["id"]]:
                        w["space"] = -s["id"]
                s["index"] = i
            for w in self.current_windows:
                if w["space"] < 0:
                    w["space"] = next(s["index"] for s in self.spaces if s["id"] == -w["space"])
        elif args[:2] == ("rule", "--add"):
            self.rules.append(dict(a.split("=", 1) for a in args[2:]))
        elif args[:2] == ("rule", "--remove"):
            self.rules = [r for r in self.rules if r["label"] != args[2]]
        else:
            raise AssertionError(args)
        return ""


class GuardianTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.path = Path(self.temporary.name)
        self.binding_lock = patch.dict(guardian.os.environ, {
            "SPACEBAR_BINDING_LOCK": str(self.path / "binding.lock"),
        })
        self.binding_lock.start()
        self.addCleanup(self.binding_lock.stop)
        self.client = Client()
        self.log = Log()
        self.now = [0]
        self.agent = guardian.Guardian(self.client, self.path, self.log, clock=lambda: self.now[0], sleep=lambda _: None)
        guardian.atomic_json(self.agent.config_path, {"version": 1, "pins": {"京ME": {"label": "Chat", "uuid": "LOST-CHAT", "index": 6, "display_uuid": "SECOND", "position": 1}}})
    def stable(self):
        self.agent.tick()
        self.now[0] += 2
        self.agent.tick()

    def original_returns(self):
        self.stable()
        for desktop in self.client.spaces:
            if desktop["id"] != 100:
                self.agent.state["spaces"][guardian.space_key(desktop)].update(index=desktop["index"], position=desktop["index"])
        config = json.loads(self.agent.config_path.read_text())
        config["restore_layout"] = True
        guardian.atomic_json(self.agent.config_path, config)
        returned = space(99, 10, "")
        returned["uuid"] = "LOST-CHAT"
        self.client.spaces.append(returned)

    def settle_return(self, rounds=8):
        for _ in range(rounds):
            self.now[0] += 2
            self.agent.tick()

    def test_signal_registration_defers_while_native_app_holds_lock(self):
        with patch.object(guardian, "LOGS", self.path), patch.object(self.agent, "install_signals") as install:
            with open(self.path / "signals.lock", "a") as lock:
                guardian.fcntl.flock(lock, guardian.fcntl.LOCK_EX | guardian.fcntl.LOCK_NB)
                self.agent.signals()
                install.assert_not_called()
            self.agent.signals()
            install.assert_called_once()

    def test_missing_chat_is_recreated_at_six_and_me_returns_without_focus(self):
        original_ids = [s["id"] for s in self.client.spaces]
        self.stable()
        self.assertEqual(len(self.client.spaces), 9)
        self.assertEqual(self.client.spaces[5]["label"], "Chat")
        self.assertEqual([s["id"] for s in self.client.spaces if s["id"] != 100], original_ids)
        self.assertEqual(self.client.current_windows[0]["space"], 6)
        self.assertEqual(sum(c[:2] == ("space", "--create") for c in self.client.commands), 1)
        self.assertEqual(len(self.client.rules), 1)

    def test_picture_viewer_can_leave_chat_while_main_window_stays_pinned(self):
        self.client.displays.append({"id": 2, "uuid": "SECOND", "index": 2})
        self.client.spaces[5].update(label="Chat", display=2, uuid="LOST-CHAT")
        self.client.current_windows.extend([
            window(11, 6, pid=1010, title="图片"),
            window(12, 6, pid=1010, title="图片查看 · private.jpg"),
        ])
        self.stable()
        self.assertEqual(self.client.current_windows[0]["space"], 6)
        self.assertIn("1010:11", self.agent.state["homes"])

        config = json.loads(self.agent.config_path.read_text())
        config["pins"]["京ME"]["exclude_title"] = "^图片"
        guardian.atomic_json(self.agent.config_path, config)
        self.client.current_windows[1].update(space=3, display=1)
        self.client.current_windows[2].update(space=3, display=1)
        self.log.records.clear()
        self.client.commands.clear()
        self.settle_return(rounds=4)

        self.assertEqual(self.client.current_windows[0]["space"], 6)
        self.assertEqual(self.client.current_windows[1]["space"], 3)
        self.assertEqual(self.client.current_windows[2]["space"], 3)
        self.assertNotIn("1010:11", self.agent.state["homes"])
        self.assertFalse(any(c[0] == "window" and c[1] in (11, 12) for c in self.client.commands))
        self.assertEqual(len(self.client.rules), 1)
        self.assertEqual(self.client.rules[0]["title!"], "^图片")
        self.assertNotIn("private.jpg", json.dumps(self.log.records))

    def test_display_loss_restores_window_when_original_desktop_survives(self):
        guardian.atomic_json(self.agent.config_path, {"version": 1, "pins": {}, "restore_layout": True})
        self.client.displays.append({"id": 2, "uuid": "SECOND", "index": 2})
        for desktop in self.client.spaces[5:]:
            desktop["display"] = 2
        self.client.current_windows = [window(10, 6, app="Browser", display=2)]
        self.stable()
        self.client.displays.pop()
        for desktop in self.client.spaces:
            desktop["display"] = 1
        self.client.current_windows[0].update(space=1, display=1)
        self.agent.tick()
        home = self.agent.state["homes"][guardian.window_key(self.client.current_windows[0])]
        self.assertTrue(home["pending"])
        self.assertEqual(home["space"], "uuid:UUID-6")
        self.now[0] += 2
        self.agent.tick()
        self.assertEqual(self.client.current_windows[0]["space"], 6)
        self.assertFalse(home["pending"])
        self.assertFalse(any(command[:2] == ("space", "--create") for command in self.client.commands))

    def test_dock_recreated_chat_is_adopted_with_original_order_without_creation(self):
        guardian.atomic_json(self.agent.config_path, {"version": 1, "pins": {}, "restore_layout": True})
        self.client.spaces[5]["label"] = "Chat"
        self.client.current_windows = [window(10, 6, app="Browser")]
        self.stable()
        self.client.spaces[5] = space(999, 6, "Chat")
        self.agent.tick()
        self.now[0] += 2
        self.agent.tick()
        self.assertEqual(self.agent.state["aliases"]["uuid:UUID-6"], "uuid:UUID-999")
        self.assertEqual(self.agent.state["spaces"]["uuid:UUID-999"]["index"], 6)
        self.assertEqual(self.client.spaces[5]["id"], 999)
        self.assertEqual(self.client.current_windows[0]["space"], 6)
        self.assertFalse(any(command[:2] == ("space", "--create") for command in self.client.commands))
        commands = len(self.client.commands)
        self.now[0] += 5
        self.agent.tick()
        self.assertEqual(len(self.client.commands), commands)

    def test_success_without_creation_is_never_retried_on_same_topology(self):
        self.client.no_create = True
        self.stable()
        for _ in range(8):
            self.now[0] += 5
            self.agent.tick()
        self.assertEqual(sum(c[:2] == ("space", "--create") for c in self.client.commands), 1)
        self.assertTrue(any(event == "create_no_effect" for event, _ in self.log.records))

    def test_failed_window_restore_is_bounded_and_main_is_not_learned(self):
        self.client.no_window_move = True
        self.stable()
        for _ in range(6):
            self.now[0] += 5
            self.agent.tick()
        moves = [c for c in self.client.commands if c[0] == "window"]
        self.assertEqual(len(moves), 1)
        home = self.agent.state["homes"][guardian.window_key(self.client.current_windows[0])]
        self.assertTrue(home["pending"])
        self.assertEqual(home["space"], "uuid:UUID-100")

    def test_window_ids_are_not_reused_across_processes(self):
        self.stable()
        self.client.current_windows = [window(10, 1, app="Browser", pid=99999)]
        self.now[0] += 3
        self.agent.tick()
        home = self.agent.state["homes"]["99999:10"]
        self.assertEqual(home["space"], "uuid:UUID-1")

    def test_fullscreen_sticky_and_dialog_windows_are_not_moved(self):
        self.client.current_windows = [window(10, 1, **{"is-native-fullscreen": True}), window(11, 1, **{"is-sticky": True}), window(12, 1, subrole="AXDialog")]
        self.stable()
        self.assertFalse(any(c[0] == "window" for c in self.client.commands))

    def test_unpinned_manual_moves_are_remembered(self):
        guardian.atomic_json(self.agent.config_path, {"version": 1, "pins": {}})
        self.client.current_windows = [window(10, 1, app="Browser")]
        self.stable()
        self.client.current_windows[0]["space"] = 3
        self.now[0] += 3
        self.agent.tick()
        self.assertEqual(self.agent.state["homes"]["1010:10"]["space"], "uuid:UUID-3")
        self.assertFalse(any(c[0] == "window" for c in self.client.commands))

    def test_topology_churn_never_mutates_desktops(self):
        for index in range(10):
            self.client.displays[0]["id"] = index
            self.now[0] += 0.5
            self.agent.tick()
        self.assertEqual(self.client.commands, [])

    def test_pending_create_is_adopted_after_restart_without_duplicate(self):
        self.agent.tick()
        self.agent.state["pending_create"]["uuid:LOST-CHAT"] = {"before": list(range(1, 9)), "display": 1, "time": __import__("time").time()}
        self.agent.save()
        self.client.spaces.append(space(100, 9, ""))
        new = guardian.Guardian(self.client, self.path, self.log, clock=lambda: self.now[0], sleep=lambda _: None)
        new.tick()
        self.now[0] += 2
        new.tick()
        self.assertFalse(any(c[:2] == ("space", "--create") for c in self.client.commands))
        self.assertEqual(self.client.spaces[5]["label"], "Chat")

    def test_fullscreen_name_conflict_never_creates_another_desktop(self):
        fullscreen = space(99, 9, "Chat")
        fullscreen["is-native-fullscreen"] = True
        self.client.spaces.append(fullscreen)
        self.stable()
        self.assertFalse(any(c[:2] == ("space", "--create") for c in self.client.commands))

    def test_returning_original_reclaims_only_our_empty_replacement(self):
        self.original_returns()
        count = len(self.client.commands)
        self.settle_return()
        mutations = self.client.commands[count:]
        destroyed = [c for c in mutations if "--destroy" in c]
        self.assertEqual(len(destroyed), 1)
        self.assertTrue(destroyed[0][2].startswith("spacebar-reclaim-"))
        self.assertEqual(len(self.client.spaces), 9)
        self.assertEqual(self.client.spaces[5]["id"], 99)
        self.assertEqual(self.client.spaces[5]["label"], "Chat")
        self.assertEqual(self.client.current_windows[0]["space"], 6)
        self.assertEqual(self.agent.state["pins"]["京ME"], "uuid:LOST-CHAT")

    def test_dialog_minimized_and_unmanaged_windows_block_reclamation(self):
        self.original_returns()
        self.settle_return(rounds=2)
        temporary = next(s for s in self.client.spaces if s["id"] == 100)
        for properties in [{"subrole": "AXDialog"}, {"is-minimized": True}, {"role": "", "subrole": ""}, {"is-sticky": True}]:
            with self.subTest(properties=properties):
                self.client.current_windows = [self.client.current_windows[0], window(200, temporary["index"], app="Other", **properties)]
                self.settle_return()
                self.assertEqual(len(self.client.spaces), 10)
                self.assertFalse(any("--destroy" in c for c in self.client.commands))

    def test_hidden_nonax_helper_is_drained_before_primary_desktop_reclamation(self):
        self.original_returns()
        self.client.displays.append({"id": 2, "uuid": "SECOND", "index": 2})
        for desktop in self.client.spaces:
            if desktop["id"] in (6, 7, 8, 99):
                desktop["display"] = 2
        for identity, position in [(6, 2), (7, 3), (8, 4)]:
            self.agent.state["spaces"]["uuid:UUID-" + str(identity)].update(display_uuid="SECOND", position=position)
        self.client.current_windows.extend([
            window(300, 3, app="Runclave", pid=4000),
            window(200, 6, app="runclave-desktop", pid=4000, role="", subrole="", **{"is-visible": False, "has-focus": False}),
            window(201, 6, app="Runclave", pid=4000, role="AXHelpTag", subrole="", **{"is-visible": False, "has-focus": False})
        ])
        moves = []
        def move(window_id, space_id):
            moves.append((window_id, space_id))
            target = next(s for s in self.client.spaces if s["id"] == space_id)
            next(w for w in self.client.current_windows if w["id"] == window_id)["space"] = target["index"]
            return {"transport": "test"}
        self.agent.auxiliary_mover = move
        self.settle_return()
        self.assertEqual(moves, [(200, 99), (201, 99)])  # Stable Space ID, not index 6/7.
        self.assertEqual([sum(s["display"] == d["index"] for s in self.client.spaces) for d in self.client.displays], [5, 4])
        self.assertEqual(next(w["space"] for w in self.client.current_windows if w["id"] == 200), 6)
        self.assertEqual(next(w["space"] for w in self.client.current_windows if w["id"] == 300), 3)
        self.assertEqual(self.client.spaces[5]["id"], 99)
        results = [fields for event, fields in self.log.records if event == "auxiliary_window_move_result"]
        self.assertEqual([r["owner_pid"] for r in results], [4000, 4000])

    def test_failed_auxiliary_transport_is_bounded_and_explains_blocker(self):
        self.original_returns()
        self.settle_return(rounds=2)
        temporary = next(s for s in self.client.spaces if s["id"] == 100)
        self.client.current_windows.append(window(200, temporary["index"], app="helper", pid=1010, role="", subrole="", **{"is-visible": False, "has-focus": False}))
        from unittest.mock import Mock
        self.agent.auxiliary_mover = Mock(side_effect=OSError("SA unavailable"))
        self.settle_return(rounds=12)
        self.agent.auxiliary_mover.assert_called_once_with(200, 99)
        self.assertEqual(len(self.client.spaces), 10)
        blockers = [fields for event, fields in self.log.records if event == "temporary_reclaim_blocked"]
        self.assertEqual(len(blockers), 1)
        self.assertEqual(blockers[0]["window_ids"], [200])
        self.assertEqual(blockers[0]["windows"][0]["role"], "")
        self.assertFalse(any("--destroy" in c for c in self.client.commands))

    def test_visible_nonax_window_with_owner_is_preserved(self):
        self.original_returns()
        self.settle_return(rounds=2)
        temporary = next(s for s in self.client.spaces if s["id"] == 100)
        self.client.current_windows.append(window(200, temporary["index"], app="helper", pid=1010, role="", subrole="", **{"is-visible": True, "has-focus": False}))
        from unittest.mock import Mock
        self.agent.auxiliary_mover = Mock()
        self.settle_return()
        self.agent.auxiliary_mover.assert_not_called()
        self.assertEqual(len(self.client.spaces), 10)

    def test_visible_or_focused_temporary_is_retained(self):
        self.original_returns()
        temporary = next(s for s in self.client.spaces if s["id"] == 100)
        for flags in [{"has-focus": True, "is-visible": False}, {"has-focus": False, "is-visible": True}]:
            temporary.update(flags)
            self.settle_return()
            self.assertEqual(len(self.client.spaces), 10)
        temporary.update({"has-focus": False, "is-visible": False})
        self.settle_return()
        self.assertEqual(len(self.client.spaces), 9)

    def test_user_renamed_temporary_is_preserved(self):
        self.original_returns()
        next(s for s in self.client.spaces if s["id"] == 100)["label"] = "My workspace"
        self.settle_return()
        self.assertEqual(len(self.client.spaces), 10)
        self.assertEqual(next(s for s in self.client.spaces if s["id"] == 100)["label"], "My workspace")
        self.assertFalse(any("--destroy" in c for c in self.client.commands))

    def test_failed_window_return_prevents_temporary_reclamation(self):
        self.original_returns()
        self.client.no_window_move = True
        self.settle_return()
        self.assertEqual(len(self.client.spaces), 10)
        self.assertEqual(self.client.current_windows[0]["space"], next(s["index"] for s in self.client.spaces if s["id"] == 100))
        self.assertFalse(any("--destroy" in c for c in self.client.commands))

    def test_no_effect_reclamation_is_attempted_once_per_topology(self):
        self.original_returns()
        self.client.no_destroy = True
        self.settle_return(rounds=15)
        self.assertEqual(len(self.client.spaces), 10)
        self.assertEqual(sum("--destroy" in c for c in self.client.commands), 1)
        self.assertEqual(sum(c[0] == "space" and len(c) == 4 and c[2] == "--label" and str(c[3]).startswith("spacebar-reclaim-") for c in self.client.commands), 1)
        self.assertIn(("temporary_reclaim_result", {"key": "uuid:UUID-100", "success": False}), self.log.records)

    def test_alias_without_creation_proof_never_authorizes_reclamation(self):
        self.original_returns()
        self.agent.state["created_spaces"].clear()
        self.settle_return()
        self.assertEqual(len(self.client.spaces), 10)
        self.assertFalse(any("--destroy" in c for c in self.client.commands))

    def test_new_window_during_final_check_prevents_reclamation(self):
        self.original_returns()
        self.settle_return(rounds=2)
        self.now[0] += 10
        self.agent.stable_since = self.now[0] - 10
        temporary = next(s for s in self.client.spaces if s["id"] == 100)
        snapshot = self.client.snapshot()
        original_snapshot = self.client.snapshot
        calls = [0]
        def late_window():
            calls[0] += 1
            if calls[0] == 2:
                self.client.current_windows.append(window(200, temporary["index"], app="Other", role="", subrole=""))
            return original_snapshot()
        with patch.object(self.client, "snapshot", side_effect=late_window):
            self.agent.reclaim_temporaries(snapshot)
        self.assertEqual(calls[0], 2)
        self.assertFalse(any("--destroy" in c for c in self.client.commands))

    def test_legacy_creation_log_migrates_proof_after_restart(self):
        self.stable()
        self.agent.state["created_spaces"].clear()
        self.agent.save()
        journal = guardian.Journal(self.path / "logs")
        journal.write("space_recreated", old=self.agent.state["spaces"]["uuid:LOST-CHAT"], new=next(s for s in self.client.spaces if s["id"] == 100))
        new = guardian.Guardian(self.client, self.path, journal, clock=lambda: self.now[0], sleep=lambda _: None)
        self.assertEqual(new.state["created_spaces"]["uuid:UUID-100"]["origin"], "uuid:LOST-CHAT")
        self.assertIn("creation_event_time", new.state["created_spaces"]["uuid:UUID-100"])

    def test_crash_after_label_preserves_acknowledged_creation_proof(self):
        self.agent.tick()
        self.agent.state["pending_create"]["uuid:LOST-CHAT"] = {"before": list(range(1, 9)), "display": 1, "time": __import__("time").time(), "acknowledged": True}
        self.agent.save()
        self.client.spaces.append(space(100, 9, "Chat"))
        new = guardian.Guardian(self.client, self.path, self.log, clock=lambda: self.now[0], sleep=lambda _: None)
        new.tick()
        self.assertEqual(new.state["created_spaces"]["uuid:UUID-100"]["origin"], "uuid:LOST-CHAT")
        self.assertEqual(new.state["pins"]["京ME"], "uuid:UUID-100")
        self.assertFalse(new.state["pending_create"])
        self.assertFalse(any(c[:2] == ("space", "--create") for c in self.client.commands))

    def test_repeated_disconnect_and_return_does_not_accumulate_desktops(self):
        with patch.object(guardian.time, "time", side_effect=lambda: 1800000000 + self.now[0]):
            self.original_returns()
            self.settle_return()
            for cycle in range(2):
                self.client.spaces = [s for s in self.client.spaces if s["uuid"] != "LOST-CHAT"]
                for index, desktop in enumerate(self.client.spaces, 1):
                    desktop["index"] = index
                self.client.current_windows[0]["space"] = 1
                self.settle_return(rounds=2)
                self.assertEqual(len(self.client.spaces), 9)
                returned = space(1000 + cycle, 10, "")
                returned["uuid"] = "LOST-CHAT"
                self.client.spaces.append(returned)
                self.settle_return()
                self.assertEqual(len(self.client.spaces), 9)
                self.assertEqual(self.client.spaces[5]["uuid"], "LOST-CHAT")
                self.assertEqual(self.client.current_windows[0]["space"], 6)
                self.assertEqual({s["id"] for s in self.client.spaces if s["uuid"] != "LOST-CHAT"}, set(range(1, 9)))

    def test_reclamation_uses_identity_label_when_indices_change_at_command_time(self):
        self.original_returns()
        command = self.client.command
        def reordered_command(*args):
            if args[:2] == ("space", "--destroy"):
                old = {s["index"]: s["id"] for s in self.client.spaces}
                temporary = next(s for s in self.client.spaces if s["id"] == 100)
                self.client.spaces.remove(temporary)
                self.client.spaces.insert(0, temporary)
                for index, desktop in enumerate(self.client.spaces, 1):
                    desktop["index"] = index
                for w in self.client.current_windows:
                    w["space"] = next(s["index"] for s in self.client.spaces if s["id"] == old[w["space"]])
            return command(*args)
        with patch.object(self.client, "command", side_effect=reordered_command):
            self.settle_return()
        self.assertEqual(len(self.client.spaces), 9)
        self.assertEqual({s["id"] for s in self.client.spaces}, set(range(1, 9)) | {99})
        self.assertEqual(self.client.current_windows[0]["space"], 6)

    def test_live_original_is_reused_when_replacement_disappears(self):
        self.stable()
        self.client.spaces = [s for s in self.client.spaces if s["id"] != 100]
        returned = space(99, 9, "")
        returned["uuid"] = "LOST-CHAT"
        self.client.spaces.append(returned)
        for index, s in enumerate(self.client.spaces, 1):
            s["index"] = index
        self.client.current_windows[0]["space"] = 1
        count = len(self.client.commands)
        self.now[0] += 2
        self.agent.tick()
        self.now[0] += 2
        self.agent.tick()
        self.assertFalse(any(c[:2] == ("space", "--create") for c in self.client.commands[count:]))
        self.assertEqual(self.client.spaces[5]["id"], 99)
        self.assertEqual(self.client.spaces[5]["label"], "Chat")
        self.assertEqual(self.client.current_windows[0]["space"], 6)

    def test_surviving_unpinned_window_returns_after_its_normal_space_disappears(self):
        guardian.atomic_json(self.agent.config_path, {"version": 1, "pins": {}})
        self.client.current_windows = [window(10, 3, app="Browser")]
        self.stable()
        self.client.spaces = [s for s in self.client.spaces if s["id"] != 3]
        for index, s in enumerate(self.client.spaces, 1):
            s["index"] = index
        self.client.current_windows[0]["space"] = 1
        self.now[0] += 2
        self.agent.tick()
        self.now[0] += 2
        self.agent.tick()
        self.assertEqual(self.client.spaces[2]["label"], "Space 3")
        self.assertEqual(self.client.current_windows[0]["space"], 3)

    def test_reconnected_display_keeps_chat_first_without_fighting_new_empty_space(self):
        self.stable()
        config = json.loads(self.agent.config_path.read_text())
        config["restore_layout"] = True
        guardian.atomic_json(self.agent.config_path, config)
        for identity, position in [(6, 2), (7, 3), (8, 4)]:
            self.agent.state["spaces"]["uuid:UUID-" + str(identity)].update(display_uuid="SECOND", position=position, index=position + 5)
        self.client.displays.append({"id": 2, "uuid": "SECOND", "index": 2})
        self.client.spaces.append(space(200, 10, "New desktop", display=2))
        self.now[0] += 2
        self.agent.tick()
        self.now[0] += 2
        self.agent.tick()
        second = [s["id"] for s in self.client.spaces if s["display"] == 2]
        self.assertEqual(second, [100, 6, 7, 8, 200])
        count = len(self.client.commands)
        for _ in range(4):
            self.now[0] += 2
            self.agent.tick()
        self.assertFalse(any(c[0] == "space" for c in self.client.commands[count:]))

    def test_explicit_window_move_is_not_undone_during_a_deleted_space_event(self):
        guardian.atomic_json(self.agent.config_path, {"version": 1, "pins": {}})
        self.client.current_windows = [window(10, 3, app="Browser")]
        self.stable()
        self.client.spaces = [s for s in self.client.spaces if s["id"] != 3]
        for index, s in enumerate(self.client.spaces, 1):
            s["index"] = index
        self.client.current_windows[0]["space"] = 1
        self.agent.note_event({"event": "window_move_intent", "window": 10, "target": 1, "request_id": "manual", "uptime": self.now[0]})
        self.agent.tick()
        self.now[0] += 2
        self.agent.tick()
        self.assertEqual(self.agent.state["homes"]["1010:10"]["space"], "uuid:UUID-1")
        self.assertFalse(any(c[0] in ("space", "window") for c in self.client.commands))
