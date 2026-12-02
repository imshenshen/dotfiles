#!/usr/bin/env python3
"""Observe logical desktops and restore surviving windows after topology loss.

Only a proven guardian-created temporary desktop may be reclaimed after its
original returns and it is empty, inactive and invisible. No focus command is
sent. Fullscreen desktops, sticky windows, dialogs and scratchpads are outside
the window restoration policy.
"""
import argparse
import copy
import datetime
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import time

from recoverSpace import Journal, NameStore, Yabai, placeholder, space_key, topology
from auxiliaryWindow import move_auxiliary_window

EVENTS = ["space_changed", "space_created", "space_destroyed", "display_changed", "display_added", "display_removed", "display_moved", "display_resized", "window_focused", "window_moved", "window_created", "window_destroyed", "application_terminated", "dock_did_restart"]
DATA = Path.home() / "Library/Application Support/SpaceBar"
LOGS = Path.home() / "Library/Logs/SpaceBar"


def atomic_json(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name("." + path.name + ".tmp")
    temporary.write_text(json.dumps(value, ensure_ascii=False, indent=2, sort_keys=True) + "\n")
    temporary.chmod(0o600)
    temporary.replace(path)


def window_key(window):
    return str(window["pid"]) + ":" + str(window["id"])


def normal_window(window):
    return window.get("role") == "AXWindow" and window.get("subrole") == "AXStandardWindow" and not any(window.get(key) for key in ("is-sticky", "is-native-fullscreen", "scratchpad")) and window.get("app") != "SpaceBar"


def windows(client, displays, pin_exclusions=None):
    try:
        result = json.loads(client.command("query", "--windows"))
        if not isinstance(result, list):
            raise ValueError("Expected window array")
    except ValueError:
        result = []
        for display in displays:
            result.extend(json.loads(client.command("query", "--windows", "--display", display["index"])))
    # No titles, URLs, text contents or unrelated environment variables in logs.
    fields = ["id", "pid", "app", "space", "display", "role", "subrole", "is-native-fullscreen", "is-sticky", "is-visible", "is-minimized", "scratchpad", "has-focus"]
    snapshots = []
    for value in result:
        window = {key: value.get(key) for key in fields}
        pattern = (pin_exclusions or {}).get(window["app"])
        if pattern and pattern.search(value.get("title") or ""):
            window["pin_excluded"] = True
        snapshots.append(window)
    return snapshots


class Guardian:
    def __init__(self, client, directory=DATA, journal=None, clock=time.monotonic, sleep=time.sleep, auxiliary_mover=move_auxiliary_window):
        self.client, self.directory = client, Path(directory)
        self.journal = journal or Journal()
        self.clock, self.sleep = clock, sleep
        self.path = self.directory / "workspace-state.json"
        self.config_path = self.directory / "workspace-pins.json"
        self.state = json.loads(self.path.read_text()) if self.path.exists() else {"version": 1, "spaces": {}, "homes": {}, "pins": {}, "attempts": {}, "pending_create": {}}
        if self.state.get("version") != 1:
            raise ValueError("Unsupported workspace state")
        self.state.setdefault("aliases", {})
        self.state.setdefault("created_spaces", {})
        self.saved_state = json.dumps(self.state, sort_keys=True)
        self.previous = None
        self.signature = None
        self.stable_since = self.clock()
        self.rule_destinations = {}
        self.manual_moves = {}
        self.event_inode, self.event_offset, self.event_buffer = None, 0, b""
        self.return_seen = {}
        self.auxiliary_mover = auxiliary_mover
        self.reclaim_blockers = {}
        self.import_creation_provenance()

    def import_creation_provenance(self):
        """Migrate only creations explicitly recorded by older guardian builds."""
        if not hasattr(self.journal, "directory"):
            return
        for suffix in [".4", ".3", ".2", ".1", ""]:
            path = self.journal.directory / ("workspace.jsonl" + suffix)
            if not path.exists():
                continue
            with path.open() as stream:
                for line in stream:
                    try:
                        entry = json.loads(line)
                        if entry.get("event") != "space_recreated":
                            continue
                        key, origin = space_key(entry["new"]), entry["old"]["key"]
                        if key in self.state["created_spaces"] or key not in self.state["spaces"] or origin not in self.family(key):
                            continue
                        origin = self.state["created_spaces"].get(origin, {}).get("origin", origin)
                        self.state["created_spaces"][key] = {"origin": origin, "label": entry["old"]["label"], "id": entry["new"]["id"], "creation_event_time": entry["time"]}
                        action = "create:" + entry["old"]["label"]
                        created_at = datetime.datetime.fromisoformat(entry["time"].replace("Z", "+00:00")).timestamp()
                        if self.state["attempts"].get(action, {}).get("time", float("inf")) <= created_at:
                            self.succeeded(action)
                        self.journal.write("creation_provenance_imported", key=key, origin=origin, creation_event_time=entry["time"])
                    except (ValueError, KeyError, TypeError):
                        continue
        self.save()

    def note_event(self, event):
        if not 0 <= self.clock() - event.get("uptime", -100) < 5:
            return
        if event.get("event") == "window_move_intent":
            self.manual_moves[event["window"]] = {"target": event["target"], "request": event["request_id"], "expires": self.clock() + 4}
        if event.get("event") == "focus_result" and event.get("phase") == "failed":
            self.manual_moves = {key: value for key, value in self.manual_moves.items() if value["request"] != event.get("id")}

    def read_events(self, path=LOGS / "events.jsonl"):
        if not path.exists():
            return
        stat = path.stat()
        if stat.st_ino != self.event_inode or stat.st_size < self.event_offset:
            self.event_inode = stat.st_ino
            self.event_offset = max(0, stat.st_size - 65536)
            self.event_buffer = b""
        with path.open("rb") as stream:
            stream.seek(self.event_offset)
            data = self.event_buffer + stream.read()
            self.event_offset = stream.tell()
        lines = data.split(b"\n")
        self.event_buffer = lines.pop()[-65536:]
        for line in lines:
            try:
                self.note_event(json.loads(line))
            except (ValueError, KeyError, TypeError):
                pass

    def manual(self, window):
        intent = self.manual_moves.get(window["id"])
        if intent and intent["expires"] < self.clock():
            self.manual_moves.pop(window["id"], None)
            return None
        return intent

    def save(self):
        # Keep active windows and a bounded recent history for app restarts.
        homes = self.state["homes"]
        if len(homes) > 1000:
            self.state["homes"] = dict(sorted(homes.items(), key=lambda item: item[1].get("seen", 0), reverse=True)[:1000])
        serialized = json.dumps(self.state, sort_keys=True)
        if serialized != self.saved_state:
            atomic_json(self.path, self.state)
            self.saved_state = serialized

    def family(self, key):
        found = {key}
        while True:
            linked = {node for pair in self.state["aliases"].items() if pair[0] in found or pair[1] in found for node in pair}
            if linked <= found:
                return found
            found.update(linked)

    def rebind(self, old, new):
        family = self.family(old)
        for home in self.state["homes"].values():
            if home["space"] in family:
                home["space"], home["pending"] = new, True
        for app, key in self.state["pins"].items():
            if key in family:
                self.state["pins"][app] = new
        self.journal.write("logical_space_rebound", previous=old, current=new)

    def sibling(self, key, snapshot):
        label = self.state["spaces"].get(key, {}).get("label")
        return next((s for s in snapshot[1] if space_key(s) in self.family(key) and not s["is-native-fullscreen"] and s.get("label", "") in ("", label)), None)

    def retired(self, snapshot):
        result = set()
        authoritative = list(self.state["pins"].values()) + [h["space"] for h in self.state["homes"].values()]
        for key in authoritative:
            temporary = self.state["created_spaces"].get(key, {})
            if temporary.get("canonical") and self.locate(temporary["canonical"], snapshot):
                continue
            if self.locate(key, snapshot) is None:
                continue
            label = self.state["spaces"].get(key, {}).get("label")
            for sibling in self.family(key) - {key}:
                space = self.locate(sibling, snapshot)
                if space is None:
                    continue
                if space.get("label", "") not in ("", label):
                    # A user repurposed a returned desktop; detach it instead of
                    # forcing it back into the old logical role.
                    self.state["aliases"] = {a: b for a, b in self.state["aliases"].items() if a != sibling and b != sibling}
                    self.state["spaces"][sibling] = self.meta(space, snapshot)
                    continue
                result.add(sibling)
        return result

    def restore_originals(self, snapshot):
        """Return logical roles to Dock's original UUID, retaining provenance."""
        for key, record in self.state["created_spaces"].items():
            temporary = self.locate(key, snapshot)
            original = self.locate(record["origin"], snapshot)
            if temporary is None or original is None or key == record["origin"]:
                self.return_seen.pop(key, None)
                continue
            label = record["label"]
            # A custom rename claims the temporary desktop for normal use.
            if temporary.get("label", "") not in ("", label, record.get("reclaim_label")) or original.get("label", "") not in ("", label):
                continue
            first_return = key not in self.return_seen
            self.return_seen.setdefault(key, self.clock())
            if first_return or record.get("canonical") != record["origin"]:
                reference = self.state["spaces"][key]
                family = self.family(key)
                self.rebind(key, record["origin"])
                self.state["aliases"] = {a: b for a, b in self.state["aliases"].items() if a not in family and b not in family}
                self.state["aliases"].update({member: record["origin"] for member in family if member != record["origin"]})
                self.state["spaces"][record["origin"]] = dict(reference, key=record["origin"], id=original["id"], uuid=original.get("uuid", ""))
                record["canonical"] = record["origin"]
                self.journal.write("original_space_returned", original=original, temporary=temporary)
                self.save()
            # Transfer the role's label before the ordinary placement/window
            # pass. The shared topology lock also excludes name recovery.
            if original.get("label") != label:
                if self.blocked("return-label:" + record["origin"], snapshot):
                    continue
                if temporary.get("label") == label:
                    self.client.command("space", temporary["index"], "--label", "")
                self.client.command("space", original["index"], "--label", label)
                updated = self.wait(lambda state: (self.locate(record["origin"], state) or {}).get("label") == label)
                if updated is not None:
                    self.succeeded("return-label:" + record["origin"])
                    snapshot = updated
        return snapshot

    def note_reclaim_blocker(self, key, reason, **fields):
        signature = json.dumps(dict(reason=reason, **fields), sort_keys=True)
        if self.reclaim_blockers.get(key) != signature:
            self.journal.write("temporary_reclaim_blocked", key=key, reason=reason, **fields)
            self.reclaim_blockers[key] = signature

    @staticmethod
    def auxiliary_candidate(window, current_windows):
        return (window.get("role") in ("", "AXHelpTag") and window.get("subrole") == ""
                and type(window.get("pid")) is int and window["pid"] > 0
                and window.get("is-visible") is False and window.get("has-focus") is False
                and not any(window.get(flag) for flag in ["is-minimized", "is-sticky", "is-native-fullscreen", "scratchpad"])
                and any(other.get("pid") == window.get("pid") and normal_window(other) for other in current_windows))

    def restore_auxiliaries(self, snapshot):
        for key, record in self.state["created_spaces"].items():
            temporary, target = self.locate(key, snapshot), self.locate(record["origin"], snapshot)
            if record.get("canonical") != record["origin"] or not temporary or not target:
                continue
            if temporary.get("has-focus") or temporary.get("is-visible") or temporary.get("label", "") not in ("", record["label"]):
                continue
            if target.get("label") != record["label"]:
                continue
            current_windows = windows(self.client, snapshot[0])
            for window in current_windows:
                if window["space"] != temporary["index"] or self.manual(window) or not self.auxiliary_candidate(window, current_windows):
                    continue
                fresh = self.client.snapshot()
                if topology(fresh) != topology(snapshot):
                    return fresh
                source = self.locate(key, fresh)
                target = self.locate(record["origin"], fresh)
                if not source or not target or source.get("has-focus") or source.get("is-visible") or target.get("label") != record["label"]:
                    continue
                latest = windows(self.client, fresh[0])
                candidate = next((w for w in latest if (w["id"], w["pid"], w["space"]) == (window["id"], window["pid"], temporary["index"])), None)
                if candidate is None or not self.auxiliary_candidate(candidate, latest):
                    continue
                if self.manual(candidate):
                    continue
                checked = self.client.snapshot()
                checked_source = self.locate(key, checked)
                if topology(checked) != topology(fresh):
                    return checked
                if not checked_source or checked_source.get("has-focus") or checked_source.get("is-visible"):
                    continue
                action = "auxiliary:" + window_key(candidate) + ":" + record["origin"]
                if self.blocked(action, fresh):
                    continue
                self.journal.write("auxiliary_window_move_started", window=candidate, source=key, target=target)
                error, transport, success, outcome = None, None, False, "no_effect"
                try:
                    transport = self.auxiliary_mover(candidate["id"], target["id"])
                    for _ in range(12):
                        actual_state = self.client.snapshot()
                        actual_target = self.locate(record["origin"], actual_state)
                        if topology(actual_state) != topology(fresh) or not actual_target:
                            error = "topology_changed"
                            break
                        actual = windows(self.client, actual_state[0])
                        result = next((w for w in actual if (w["id"], w["pid"]) == (candidate["id"], candidate["pid"])), None)
                        if result is None or result["space"] == actual_target["index"]:
                            success = True
                            outcome = "closed" if result is None else "moved"
                            self.succeeded(action)
                            break
                        self.sleep(0.1)
                except (OSError, ValueError, RuntimeError) as failure:
                    error = str(failure)
                    outcome = "error"
                self.journal.write("auxiliary_window_move_result", window=candidate["id"], owner_pid=candidate["pid"], source=key, target=record["origin"], success=success, outcome=outcome, transport=transport, error=error)
        return self.client.snapshot()

    def reclaim_temporaries(self, snapshot):
        """Never reduce desktop count based on a count, position or empty label."""
        for key, record in self.state["created_spaces"].items():
            if record.get("canonical") != record["origin"] or self.clock() - self.return_seen.get(key, self.clock()) < 5:
                continue
            if self.clock() - self.stable_since < 5:
                continue
            latest = self.client.snapshot()
            if topology(latest) != topology(snapshot):
                return latest
            temporary = self.locate(key, latest)
            original = self.locate(record["origin"], latest)
            if temporary is None or original is None:
                continue
            if temporary.get("label", "") not in ("", record["label"], record.get("reclaim_label")) or original.get("label") != record["label"]:
                continue
            if temporary.get("has-focus", False) or temporary.get("is-visible", False):
                self.note_reclaim_blocker(key, "active_or_visible")
                continue
            if temporary.get("windows"):
                blockers = [w for w in windows(self.client, latest[0]) if w["space"] == temporary["index"]]
                self.note_reclaim_blocker(key, "windows_remaining", window_ids=temporary["windows"], windows=blockers)
                continue
            if sum(s["display"] == temporary["display"] and not s["is-native-fullscreen"] for s in latest[1]) <= 1:
                continue
            # Query all windows, including minimized/unmanaged/dialog/sticky
            # windows. A window that cannot be restored prevents reclamation.
            blockers = [w for w in windows(self.client, latest[0]) if w["space"] == temporary["index"]]
            if blockers:
                self.note_reclaim_blocker(key, "windows_remaining", window_ids=[w["id"] for w in blockers], windows=blockers)
                continue
            checked = self.client.snapshot()
            candidate = self.locate(key, checked)
            checked_original = self.locate(record["origin"], checked)
            if topology(checked) != topology(latest) or candidate is None or checked_original is None or checked_original.get("label") != record["label"]:
                return checked
            if candidate.get("has-focus", False) or candidate.get("is-visible", False) or candidate.get("windows") or candidate.get("label", "") not in ("", record["label"], record.get("reclaim_label")):
                continue
            if self.blocked("reclaim:" + key, checked, reserve=False):
                continue
            # Destructive commands must use a verified unique label, never an
            # index that display hotplug can change between query and command.
            token = "spacebar-reclaim-" + hashlib.sha256(key.encode()).hexdigest()[:20]
            if any(s.get("label") == token and space_key(s) != key for s in checked[1]):
                continue
            record["reclaim_label"] = token
            self.save()
            if candidate.get("label") != token:
                if self.blocked("reclaim-label:" + key, checked):
                    continue
                self.client.command("space", candidate["index"], "--label", token)
            try:
                marked = self.wait(lambda state: (self.locate(key, state) or {}).get("label") == token)
                if marked is None or topology(marked) != topology(checked):
                    continue
                self.succeeded("reclaim-label:" + key)
                if any(w["space"] == self.locate(key, marked)["index"] for w in windows(self.client, marked[0])):
                    continue
                final = self.client.snapshot()
                target = self.locate(key, final)
                parent = self.locate(record["origin"], final)
                if topology(final) != topology(marked) or not target or not parent or parent.get("label") != record["label"]:
                    continue
                if target.get("label") != token or target.get("has-focus") or target.get("is-visible") or target.get("windows"):
                    continue
                if self.blocked("reclaim:" + key, final):
                    continue
                self.journal.write("temporary_reclaim_started", temporary=target, original=parent, provenance=record)
                self.client.command("space", "--destroy", token)
                updated = self.wait(lambda state: not any(space_key(s) == key for s in state[1]))
                self.journal.write("temporary_reclaim_result", key=key, success=updated is not None)
                if updated is not None:
                    record["reclaimed_at"] = time.time()
                    self.reclaim_blockers.pop(key, None)
                    self.state["attempts"]["reclaim:" + key]["success"] = True
                    self.save()
                    return updated  # At most one reclamation in a pass.
            finally:
                remaining = self.locate(key, self.client.snapshot())
                if remaining and remaining.get("label") == token:
                    self.client.command("space", token, "--label", "")
                self.save()
        return snapshot

    def config(self):
        if not self.config_path.exists():
            return {"version": 1, "pins": {}}
        config = json.loads(self.config_path.read_text())
        if config.get("version") != 1 or not isinstance(config.get("pins"), dict):
            raise ValueError("Unsupported pin configuration")
        return config

    def meta(self, space, snapshot):
        display = next(d for d in snapshot[0] if d["index"] == space["display"])
        ordered = sorted((s for s in snapshot[1] if s["display"] == space["display"] and not s["is-native-fullscreen"]), key=lambda s: s["index"])
        key = space_key(space)
        old = self.state["spaces"].get(key, {})
        return {"key": key, "id": space["id"], "label": space.get("label") or old.get("label", ""), "index": space["index"], "display_uuid": display.get("uuid", ""), "position": next(i + 1 for i, s in enumerate(ordered) if s["id"] == space["id"])}

    def blocked(self, action, snapshot, reserve=True):
        fingerprint = hashlib.sha256(repr(topology(snapshot)).encode()).hexdigest()
        previous = self.state["attempts"].get(action)
        if previous and (time.time() - previous["time"] < 3 or (previous["fingerprint"] == fingerprint and not previous.get("success"))):
            return True
        if not reserve:
            return False
        self.state["attempts"][action] = {"fingerprint": fingerprint, "time": time.time()}
        self.save()  # Persist the budget BEFORE executing a mutation.
        return False

    def succeeded(self, action):
        if action in self.state["attempts"]:
            self.state["attempts"][action]["success"] = True

    def wait(self, predicate):
        for _ in range(12):
            current = self.client.snapshot()
            if predicate(current):
                return current
            self.sleep(0.1)
        return None

    def record_creation(self, reference, space, pending):
        key, new_key = reference["key"], space_key(space)
        if not pending.get("acknowledged") or new_key in self.family(key):
            return
        origin = self.state["created_spaces"].get(key, {}).get("origin", key)
        self.state["created_spaces"].setdefault(new_key, {"origin": origin, "label": reference["label"], "id": space["id"], "created_at": time.time()})
        self.save()  # Provenance survives a crash while assigning the label.

    def adopt(self, reference, space):
        old_key, new_key = reference["key"], space_key(space)
        pending = self.state["pending_create"].get(old_key)
        if pending and space["id"] not in pending["before"] and space["display"] == pending["display"] and time.time() - pending["time"] <= 5:
            self.record_creation(reference, space, pending)
            if pending.get("acknowledged"):
                self.succeeded("create:" + reference["label"])
        self.state["spaces"][new_key] = dict(reference, key=new_key, id=space["id"], uuid=space.get("uuid", ""))
        if old_key != new_key:
            self.state["aliases"][old_key] = new_key
            self.rebind(old_key, new_key)
        self.state["pending_create"].pop(old_key, None)
        self.journal.write("logical_space_adopted", previous=reference, current=space)
        self.save()
        return space

    def create(self, reference, snapshot):
        key = reference["key"]
        saved_label = NameStore(self.directory / "space-names.json").load()["names"].get(key)
        if saved_label and (not placeholder(saved_label) or not reference.get("label")):
            reference = dict(reference, label=saved_label)
        matching = [s for s in snapshot[1] if s.get("label") == reference["label"]]
        if len(matching) == 1 and not matching[0]["is-native-fullscreen"]:
            # Dock may already have recreated the desktop with a fresh UUID.
            # Reuse that verified role instead of appending another desktop or
            # treating the system replacement as a new end-of-profile entry.
            return self.adopt(reference, matching[0])
        if matching:
            self.journal.write("create_name_conflict", target=reference)
            return None
        pending = self.state["pending_create"].get(key)
        if pending:
            candidates = [s for s in snapshot[1] if s["id"] not in pending["before"] and not s["is-native-fullscreen"] and s["display"] == pending["display"]]
            if len(candidates) != 1 or time.time() - pending["time"] > 5:
                return None
            created = candidates[0]
            if created.get("label") and created["label"] != reference["label"]:
                self.journal.write("create_adoption_blocked", target=reference, candidate=created)
                return None
        else:
            if self.blocked("create:" + reference["label"], snapshot):
                return None
            display = next((d for d in snapshot[0] if d.get("uuid") == reference.get("display_uuid")), snapshot[0][0])
            before = [s["id"] for s in snapshot[1]]
            self.state["pending_create"][key] = {"before": before, "display": display["index"], "time": time.time()}
            self.save()
            self.client.command("space", "--create", display["index"])
            self.state["pending_create"][key]["acknowledged"] = True
            self.save()
            after = self.wait(lambda state: any(s["id"] not in before and not s["is-native-fullscreen"] for s in state[1]))
            if after is None:
                self.journal.write("create_no_effect", target=reference)
                return None
            return self.create(reference, after)
        self.record_creation(reference, created, pending)
        self.client.command("space", created["index"], "--label", reference["label"])
        after = self.wait(lambda state: any(s["id"] == created["id"] and s.get("label") == reference["label"] for s in state[1]))
        if after is None:
            self.journal.write("label_no_effect", target=reference)
            return None
        new = next(s for s in after[1] if s["id"] == created["id"])
        self.succeeded("create:" + reference["label"])
        new_key = space_key(new)
        self.state["spaces"][new_key] = dict(reference, key=new_key, id=new["id"], uuid=new.get("uuid", ""))
        self.state["aliases"][key] = new_key
        self.rebind(key, new_key)
        del self.state["pending_create"][key]
        self.journal.write("space_recreated" if new_key in self.state["created_spaces"] else "pending_space_adopted", old=reference, new=new)
        self.save()
        return new

    def locate(self, key, snapshot):
        return next((s for s in snapshot[1] if space_key(s) == key and not s["is-native-fullscreen"]), None)

    def place(self, space, reference, snapshot):
        key = space_key(space)
        preferred = next((d for d in snapshot[0] if d.get("uuid") and d.get("uuid") == reference.get("display_uuid")), None)
        if preferred and space["display"] != preferred["index"]:
            if self.blocked("display:" + key, snapshot):
                return snapshot
            self.client.command("space", space["index"], "--display", preferred["index"])
            after = self.wait(lambda state: (self.locate(key, state) or {}).get("display") == preferred["index"])
            if after is None:
                self.journal.write("space_display_no_effect", target=reference)
                return snapshot
            snapshot = after
            self.succeeded("display:" + key)
            space = self.locate(key, snapshot)
        ordered = sorted((s for s in snapshot[1] if s["display"] == space["display"] and not s["is-native-fullscreen"]), key=lambda s: s["index"])
        # Rank the live logical desktops, rather than reserving holes for an
        # intentionally removed empty desktop. Unknown/returned desktops go
        # after the known profile so two desktops never fight for one slot.
        retired = self.retired(snapshot)
        pinned = set(self.state["pins"].values())
        collapsed = len(snapshot[0]) == 1 and any(self.state["spaces"].get(space_key(s), {}).get("display_uuid") not in (None, "", snapshot[0][0].get("uuid")) for s in snapshot[1] if not s["is-native-fullscreen"])
        if preferred and not collapsed:
            candidates = [s for s in snapshot[1] if not s["is-native-fullscreen"] and space_key(s) not in retired and self.state["spaces"].get(space_key(s), {}).get("display_uuid") == reference.get("display_uuid")]
            candidates.sort(key=lambda s: (self.state["spaces"][space_key(s)].get("position", 999), 0 if space_key(s) in pinned else 1, self.state["spaces"][space_key(s)].get("index", 999), s["id"]))
        else:
            candidates = [s for s in ordered if space_key(s) not in retired]
            candidates.sort(key=lambda s: (self.state["spaces"].get(space_key(s), {}).get("index", 999), 0 if space_key(s) in pinned else 1, s["id"]))
        position = next((i + 1 for i, s in enumerate(candidates) if s["id"] == space["id"]), len(ordered))
        destination = min(max(1, position), len(ordered)) - 1
        source = next(i for i, s in enumerate(ordered) if s["id"] == space["id"])
        if source != destination and not self.blocked("order:" + key, snapshot):
            self.client.command("space", space["index"], "--move", ordered[destination]["index"])
            after = self.wait(lambda state: (self.locate(key, state) or {}).get("index") == ordered[destination]["index"])
            if after is not None:
                self.succeeded("order:" + key)
                return after
            self.journal.write("space_order_no_effect", target=reference)
        return snapshot

    def observe(self, snapshot, current_windows, config):
        NameStore(self.directory / "space-names.json").capture(snapshot[1])
        signature = topology(snapshot)
        changed = signature != self.signature
        if changed:
            self.signature, self.stable_since = signature, self.clock()
        compact = {"displays": snapshot[0], "spaces": snapshot[1], "windows": current_windows}
        if compact != self.previous:
            if self.previous:
                old_spaces = {space_key(s): s for s in self.previous["spaces"]}
                live_keys = {space_key(s) for s in snapshot[1]}
                removed = [s for key, s in old_spaces.items() if key not in live_keys]
                if removed:
                    self.journal.write("spaces_disappeared", spaces=removed, displays=snapshot[0])
                old_windows = {window_key(w): w for w in self.previous["windows"]}
                for window in current_windows:
                    old = old_windows.get(window_key(window))
                    if old and (old["space"], old["display"]) != (window["space"], window["display"]):
                        self.journal.write("window_migrated", before=old, after=window)
            self.journal.write("workspace_snapshot", **compact)
            self.previous = copy.deepcopy(compact)
        live = {space_key(s): s for s in snapshot[1] if not s["is-native-fullscreen"]}
        # Pinned app locations are explicit. Other apps can have windows on many
        # desktops, so remember each live window separately, never by app alone.
        for app, spec in config["pins"].items():
            target_key = self.state["pins"].get(app) or ("uuid:" + spec["uuid"].upper() if spec.get("uuid") else None)
            original = "uuid:" + spec["uuid"].upper() if spec.get("uuid") else None
            if original and target_key and original != target_key and original in self.state["spaces"]:
                self.state["aliases"].setdefault(original, target_key)
            target = self.locate(target_key, snapshot) if target_key else None
            if target is None and target_key:
                target = self.sibling(target_key, snapshot)
                if target:
                    new_key = space_key(target)
                    self.rebind(target_key, new_key)
                    target_key = new_key
            if target is None:
                target = next((s for s in live.values() if s.get("label") == spec["label"]), None)
                reference = self.state["spaces"].get(target_key)
                if target and reference and space_key(target) != target_key:
                    self.adopt(reference, target)
            target_key = space_key(target) if target else target_key
            if target_key:
                self.state["pins"][app] = target_key
                if target_key not in self.state["spaces"]:
                    self.state["spaces"][target_key] = dict(spec, key=target_key)
        for space in sorted(live.values(), key=lambda s: s["index"]):
            key = space_key(space)
            meta = self.meta(space, snapshot)
            if key not in self.state["spaces"]:
                existing = list(self.state["spaces"].values())
                if any(m.get("index") == meta["index"] for m in existing):
                    meta["index"] = max(m.get("index", 0) for m in existing) + 1
                positions = [m.get("position", 0) for m in existing if m.get("display_uuid") == meta["display_uuid"]]
                if positions and meta["position"] <= max(positions):
                    meta["position"] = max(positions) + 1
                self.state["spaces"][key] = meta
            elif space.get("label"):
                old_label = self.state["spaces"][key].get("label", "")
                if not (old_label and not placeholder(old_label) and placeholder(space["label"])):
                    self.state["spaces"][key]["label"] = space["label"]
        for window in current_windows:
            if window.get("pin_excluded"):
                self.state["homes"].pop(window_key(window), None)
                continue
            if not normal_window(window):
                continue
            space = next((s for s in live.values() if s["index"] == window["space"]), None)
            if space is None:
                continue
            key = window_key(window)
            home = self.state["homes"].get(key)
            pin = self.state["pins"].get(window["app"])
            intent = self.manual(window)
            if pin:
                seen = home.get("seen", 0) if home else 0
                self.state["homes"][key] = {"app": window["app"], "space": pin, "pending": space_key(space) != pin, "seen": seen if time.time() - seen < 60 else time.time()}
            elif home is None or home["app"] != window["app"]:
                self.state["homes"][key] = {"app": window["app"], "space": space_key(space), "pending": False, "seen": time.time()}
            else:
                if intent and window["space"] == intent["target"]:
                    home.update(space=space_key(space), pending=False)
                    self.manual_moves.pop(window["id"], None)
                    continue
                if time.time() - home["seen"] >= 60:
                    home["seen"] = time.time()
                if home["space"] not in live:
                    home["pending"] = True  # Never learn Main after a lost desktop.
                    sibling = self.sibling(home["space"], snapshot)
                    if sibling:
                        self.rebind(home["space"], space_key(sibling))
                elif space_key(space) != home["space"] and space_key(space) in self.family(home["space"]):
                    home["pending"] = True
                elif space_key(space) != home["space"] and (changed or self.clock() - self.stable_since < 1.5):
                    # macOS can eject a window while its original desktop still
                    # survives on the remaining display. Do not learn that
                    # topology-induced migration as an intentional user move.
                    home["pending"] = True
                elif not home.get("pending") and not changed and self.clock() - self.stable_since >= 1.5:
                    home["space"] = space_key(space)  # Intentional normal moves.
        self.save()

    def heal(self, snapshot, current_windows, config, pin_exclusions):
        if self.clock() - self.stable_since < 1.5:
            return
        lock_path = Path(os.environ.get("SPACEBAR_BINDING_LOCK", "/tmp/spacebar-bindSpace-" + str(os.getuid()) + ".lock"))
        with open(lock_path, "a") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                return
            fresh = self.client.snapshot()
            if topology(fresh) != topology(snapshot):
                return
            fresh = self.restore_originals(fresh)
            needed = set(self.state["pins"].values())
            for window in current_windows:
                home = self.state["homes"].get(window_key(window))
                if home and home.get("pending") and not self.manual(window):
                    needed.add(home["space"])
            if config.get("restore_layout", False):
                retired = self.retired(fresh)
                needed.update(space_key(s) for s in fresh[1] if space_key(s) in self.state["spaces"] and space_key(s) not in retired and not s["is-native-fullscreen"])
            created_this_pass = False
            for key in sorted(needed, key=lambda k: self.state["spaces"].get(k, {}).get("index", 999)):
                reference = self.state["spaces"].get(key)
                if not reference or not reference.get("label"):
                    continue
                target = self.locate(key, fresh)
                if target is None:
                    if created_this_pass:
                        continue
                    target = self.create(reference, fresh)
                    if target is None:
                        continue
                    created_this_pass = True
                    # One creation per pass, with a fresh, verified identity.
                    fresh = self.client.snapshot()
                    key = space_key(target)
                if not target.get("label"):
                    label = NameStore(self.directory / "space-names.json").load()["names"].get(key) or reference["label"]
                    if not any(s.get("label") == label and s["id"] != target["id"] for s in fresh[1]) and not self.blocked("label:" + key, fresh):
                        self.client.command("space", target["index"], "--label", label)
                        updated = self.wait(lambda state: (self.locate(key, state) or {}).get("label") == label)
                        if updated is not None:
                            self.succeeded("label:" + key)
                            fresh = updated
                            target = self.locate(key, fresh)
                fresh = self.place(target, reference, fresh)
            live_windows = windows(self.client, fresh[0], pin_exclusions)
            for window in live_windows:
                home = self.state["homes"].get(window_key(window))
                if not home or window.get("pin_excluded") or not normal_window(window) or window.get("is-minimized"):
                    continue
                if window["app"] not in self.state["pins"] and self.manual(window):
                    continue
                if not home.get("pending") and window["app"] not in self.state["pins"]:
                    continue
                target = self.locate(home["space"], fresh)
                if target is None:
                    continue
                if window["space"] == target["index"]:
                    home["pending"] = False
                    continue
                if self.blocked("window:" + window_key(window) + ":" + home["space"], fresh):
                    continue
                # --space without ^ and without --focus preserves user focus.
                self.client.command("window", window["id"], "--space", target["index"])
                actual = windows(self.client, fresh[0])
                success = any(w["id"] == window["id"] and w["pid"] == window["pid"] and w["space"] == target["index"] for w in actual)
                self.journal.write("window_restore_result", app=window["app"], window=window["id"], target=target, success=success)
                if success:
                    home["pending"] = False
                    action = "window:" + window_key(window) + ":" + home["space"]
                    self.state["attempts"][action]["success"] = True
            fresh = self.restore_auxiliaries(fresh)
            fresh = self.reclaim_temporaries(fresh)
            rules = json.loads(self.client.command("rule", "--list"))
            for app, key in self.state["pins"].items():
                target = self.locate(key, fresh)
                if target is None:
                    continue
                label = "local.spacebar.pin." + hashlib.sha256(app.encode()).hexdigest()[:12]
                pattern = pin_exclusions.get(app)
                fingerprint = (key, target["index"], pattern.pattern if pattern else None)
                if self.rule_destinations.get(app) == fingerprint and any(r.get("label") == label for r in rules):
                    continue
                if any(r.get("label") == label for r in rules):
                    self.client.command("rule", "--remove", label)
                filters = ["app=^" + re.escape(app) + "$", "role=^AXWindow$", "subrole=^AXStandardWindow$"]
                if pattern:
                    filters.append("title!=" + pattern.pattern)
                self.client.command("rule", "--add", "label=" + label, *filters, "space=" + str(target["index"]))
                self.rule_destinations[app] = fingerprint
            self.save()

    def tick(self):
        config = self.config()
        pin_exclusions = {
            app: re.compile(spec["exclude_title"])
            for app, spec in config["pins"].items()
            if spec.get("exclude_title")
        }
        snapshot = self.client.snapshot()
        current_windows = windows(self.client, snapshot[0], pin_exclusions)
        self.observe(snapshot, current_windows, config)
        if config.get("enabled", True):
            self.heal(snapshot, current_windows, config, pin_exclusions)

    def signals(self):
        LOGS.mkdir(parents=True, exist_ok=True, mode=0o700)
        with open(LOGS / "signals.lock", "a") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                return
            self.install_signals()

    def install_signals(self):
        helper = Path("/Applications/SpaceBar.app/Contents/MacOS/SpaceBar")
        if not helper.is_file():
            return
        current = json.loads(self.client.command("signal", "--list"))
        for event in EVENTS:
            label = "local.spacebar." + event
            action = "'" + str(helper).replace("'", "'\\''") + "' --notify " + event
            if any(s.get("label") == label and s.get("action") == action for s in current):
                continue
            if any(s.get("label") == label for s in current):
                self.client.command("signal", "--remove", label)
            self.client.command("signal", "--add", "event=" + event, "label=" + label, "action=" + action)


def diagnose(client, directory=DATA, logs=LOGS):
    import datetime
    target = logs / ("incident-" + datetime.datetime.now().strftime("%Y%m%d-%H%M%S-%f"))
    target.mkdir(parents=True, mode=0o700)
    snapshot = client.snapshot()
    import socket
    files = {"app": Path("/Applications/SpaceBar.app/Contents/MacOS/SpaceBar"), "guardian": Path(__file__), "name_recovery": Path(__file__).with_name("recoverSpace.py"), "auxiliary_mover": Path(__file__).with_name("auxiliaryWindow.py")}
    versions = {name: hashlib.sha256(path.read_bytes()).hexdigest() for name, path in files.items() if path.exists()}
    atomic_json(target / "current.json", {"host": socket.gethostname(), "versions": versions, "displays": snapshot[0], "spaces": snapshot[1], "windows": windows(client, snapshot[0]), "rules": json.loads(client.command("rule", "--list")), "signals": json.loads(client.command("signal", "--list"))})
    for name in ["workspace-state.json", "workspace-pins.json", "space-names.json"]:
        if (directory / name).exists():
            shutil.copy2(directory / name, target / name)
    for name in ["events.jsonl", "workspace.jsonl", "events.jsonl.1", "workspace.jsonl.1"]:
        if (logs / name).exists():
            (target / name).write_bytes((logs / name).read_bytes()[-2 * 1024 * 1024:])
            (target / name).chmod(0o600)
    print(target)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--once", action="store_true")
    parser.add_argument("--diagnose", action="store_true")
    arguments = parser.parse_args()
    journal = Journal()
    client = Yabai("/opt/homebrew/bin/yabai" if Path("/opt/homebrew/bin/yabai").is_file() else "/usr/local/bin/yabai", source="guardian", journal=journal)
    if arguments.diagnose:
        diagnose(client)
        return
    DATA.mkdir(parents=True, exist_ok=True)
    with open(DATA / "guardian.lock", "a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            print("Guardian already running")
            return
        guardian = Guardian(client, journal=journal)
        journal.write("guardian_started")
        next_tick = 0
        next_signals = 0
        event_stamp = None
        while True:
            now = time.monotonic()
            try:
                event_file = LOGS / "events.jsonl"
                stamp = (event_file.stat().st_ino, event_file.stat().st_mtime_ns) if event_file.exists() else None
                if stamp != event_stamp:
                    event_stamp = stamp
                    guardian.read_events(event_file)
                    next_tick = min(next_tick, now + 0.15)
                if now >= next_signals:
                    guardian.signals()
                    next_signals = now + 30
                if now >= next_tick:
                    guardian.tick()
                    next_tick = now + (0.5 if now - guardian.stable_since < 2 else 5)
                if arguments.once:
                    guardian.sleep(1.6)
                    guardian.tick()
                    return
            except Exception as error:
                journal.write("guardian_error", error=str(error))
                if arguments.once:
                    raise
                next_tick = now + 5
                next_signals = now + 30
            time.sleep(0.1)


if __name__ == "__main__":
    main()
