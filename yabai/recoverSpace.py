#!/usr/bin/env python3
"""Persist labels and recover them after a stable, non-destructive snapshot."""
import argparse
import fcntl
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time
import datetime


class Journal:
    def __init__(self, directory=None):
        self.directory = Path(directory or Path.home() / "Library/Logs/SpaceBar")

    def write(self, event, **fields):
        try:
            self.directory.mkdir(parents=True, exist_ok=True, mode=0o700)
            path = self.directory / "workspace.jsonl"
            with open(self.directory / "workspace.lock", "a") as lock:
                fcntl.flock(lock, fcntl.LOCK_EX)
                if path.exists() and path.stat().st_size >= 4 * 1024 * 1024:
                    for index in range(3, 0, -1):
                        source = Path(str(path) + "." + str(index))
                        destination = Path(str(path) + "." + str(index + 1))
                        if destination.exists():
                            destination.unlink()
                        if source.exists():
                            source.replace(destination)
                    path.replace(Path(str(path) + ".1"))
                record = dict(fields, event=event, time=datetime.datetime.now().astimezone().isoformat(timespec="milliseconds"), uptime=time.monotonic(), pid=os.getpid())
                with open(path, "a") as output:
                    os.chmod(path, 0o600)
                    output.write(json.dumps(record, ensure_ascii=False, separators=(",", ":")) + "\n")
        except OSError:
            pass


def space_key(space):
    uuid = space.get("uuid")
    return "uuid:" + uuid.upper() if uuid else "id:" + str(space["id"])


def placeholder(label):
    return not label or label in ("🌈 Main", "💬 Chat", "🎸 Media") or re.fullmatch(r"(?:[0-9]+|🏖 Free[0-9]+)", label) is not None


def topology(snapshot):
    displays, spaces = snapshot
    return (sorted((d["id"], d.get("uuid", ""), d["index"]) for d in displays),
            sorted((s["id"], s.get("uuid", ""), s["index"], s["display"], s["is-native-fullscreen"]) for s in spaces))


class NameStore:
    def __init__(self, path):
        self.path = Path(path)

    def load(self):
        if not self.path.exists():
            return {"version": 1, "names": {}}
        state = json.loads(self.path.read_text())
        if state.get("version") != 1 or not isinstance(state.get("names"), dict):
            raise ValueError("Unsupported Space name archive")
        if not all(isinstance(key, str) and isinstance(value, str) for key, value in state["names"].items()):
            raise ValueError("Invalid Space name archive")
        return state

    def capture(self, spaces):
        self.path.parent.mkdir(parents=True, exist_ok=True)
        with open(str(self.path) + ".lock", "a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            state = self.load()
            before = dict(state["names"])
            for space in spaces:
                label = space.get("label", "")
                if space["is-native-fullscreen"]:
                    continue
                key = space_key(space)
                legacy_key = "id:" + str(space["id"])
                if key != legacy_key and legacy_key in state["names"]:
                    legacy = state["names"][legacy_key]
                    if key not in state["names"] or (placeholder(state["names"][key]) and placeholder(label) and not placeholder(legacy)):
                        state["names"][key] = legacy
                    del state["names"][legacy_key]
                if not label:
                    continue
                if key not in state["names"] or not placeholder(label):
                    state["names"][key] = label
            if before == state["names"]:
                return
            descriptor, temporary = tempfile.mkstemp(prefix=".space-names-", dir=self.path.parent)
            try:
                with os.fdopen(descriptor, "w") as output:
                    json.dump(state, output, ensure_ascii=False, indent=2, sort_keys=True)
                    output.write("\n")
                os.replace(temporary, self.path)
            finally:
                if os.path.exists(temporary):
                    os.unlink(temporary)


class Yabai:
    def __init__(self, executable, source="name_recovery", journal=None):
        self.executable = executable
        self.source = source
        self.journal = journal or Journal()

    def command(self, *arguments):
        mutation = arguments[0] != "query" and not (arguments[0] in ("rule", "signal") and arguments[1:] == ("--list",))
        if mutation:
            self.journal.write("command_started", source=self.source, arguments=arguments)
        try:
            result = subprocess.check_output([self.executable, "-m", *map(str, arguments)], stderr=subprocess.PIPE, timeout=3).decode()
            if mutation:
                self.journal.write("command_finished", source=self.source, arguments=arguments, success=True)
            return result
        except subprocess.SubprocessError as error:
            if mutation:
                self.journal.write("command_failed", source=self.source, arguments=arguments, error=str(error), stderr=(getattr(error, "stderr", None) or b"").decode(errors="replace"))
            raise

    def snapshot(self):
        # Per-display fallback also supports yabai builds with truncated global
        # arrays. A malformed display/Space response invalidates the whole read.
        try:
            displays = json.loads(self.command("query", "--displays"))
            spaces = json.loads(self.command("query", "--spaces"))
            if not isinstance(displays, list) or not isinstance(spaces, list):
                raise ValueError("Expected arrays")
        except (ValueError, subprocess.CalledProcessError):
            displays, spaces = [], []
            for index in range(1, 17):
                try:
                    display = json.loads(self.command("query", "--displays", "--display", index))
                except subprocess.CalledProcessError:
                    if not displays:
                        raise
                    break
                if display["index"] != index:
                    raise ValueError("Display index changed during query")
                group = json.loads(self.command("query", "--spaces", "--display", index))
                if not isinstance(group, list) or not group or any(s["display"] != index for s in group):
                    raise ValueError("Incomplete display Spaces")
                displays.append(display)
                spaces.extend(group)
            else:
                raise ValueError("Display enumeration did not finish")
        if not displays or not spaces or len({s["id"] for s in spaces}) != len(spaces):
            raise ValueError("Incomplete Space snapshot")
        if any(not any(d["index"] == s["display"] for d in displays) for s in spaces):
            raise ValueError("Space refers to a missing display")
        topology((displays, spaces))  # Validate required identity fields.
        return displays, spaces


def stable_snapshot(client, stable_seconds=1.5, timeout=12, clock=time.monotonic, sleep=time.sleep):
    deadline = clock() + timeout
    previous = None
    stable_since = clock()
    while clock() < deadline:
        try:
            snapshot = client.snapshot()
            identity = topology(snapshot)
            if identity != previous:
                previous, stable_since = identity, clock()
            if clock() - stable_since >= stable_seconds:
                return snapshot
        except (ValueError, KeyError, subprocess.SubprocessError):
            previous, stable_since = None, clock()
        sleep(0.25)
    raise TimeoutError("显示器 / Space 拓扑尚未稳定，已跳过本次恢复。")


def default_name(index):
    return {1: "🌈 Main", 6: "💬 Chat", 7: "🎸 Media"}.get(index, "🏖 Free" + str(index - 1))


def recover(client, store, snapshot):
    baseline = topology(snapshot)
    store.capture(snapshot[1])
    names = store.load()["names"]
    restored = 0
    for original in sorted(snapshot[1], key=lambda s: s["index"]):
        if original["is-native-fullscreen"]:
            continue
        label = original.get("label", "")
        saved = names.get(space_key(original))
        if label and (not placeholder(label) or not saved or saved == label):
            continue
        current = client.snapshot()
        if topology(current) != baseline:
            return {"restored": restored, "aborted": "topology changed"}
        space = next(s for s in current[1] if s["id"] == original["id"])
        label = space.get("label", "")
        # A CLI/UI rename that happened during recovery wins immediately.
        saved = store.load()["names"].get(space_key(space))
        desired = saved if saved and placeholder(label) else (default_name(space["index"]) if not label else label)
        if desired == label:
            continue
        holders = [s for s in current[1] if s["id"] != space["id"] and s.get("label") == desired]
        latest_names = store.load()["names"]
        # A restart can put default labels on the wrong UUIDs. Resolve cycles by
        # clearing only an archived placeholder that itself needs restoration;
        # never clear a current custom label or an unknown desktop's label.
        if any(s["is-native-fullscreen"] or not placeholder(s["label"]) or not latest_names.get(space_key(s)) or latest_names[space_key(s)] == s["label"] for s in holders):
            continue
        for holder in holders:
            fresh = client.snapshot()
            if topology(fresh) != baseline:
                return {"restored": restored, "aborted": "topology changed"}
            live = next(s for s in fresh[1] if s["id"] == holder["id"])
            if live.get("label") != holder["label"] or store.load()["names"].get(space_key(live)) == live["label"]:
                return {"restored": restored, "aborted": "label changed"}
            client.command("space", live["index"], "--label")
        # Revalidate after clearing a conflicting default too.
        if holders:
            current = client.snapshot()
            if topology(current) != baseline:
                return {"restored": restored, "aborted": "topology changed"}
            live = next(s for s in current[1] if s["id"] == space["id"])
            if live.get("label") != label or store.load()["names"].get(space_key(live)) != saved:
                return {"restored": restored, "aborted": "label changed"}
        client.command("space", space["index"], "--label", desired)
        restored += 1
    final = client.snapshot()
    if topology(final) != baseline:
        return {"restored": restored, "aborted": "topology changed"}
    store.capture(final[1])
    return {"restored": restored}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--capture", action="store_true", help="Only save existing names; no yabai mutations")
    arguments = parser.parse_args()
    executable = os.environ.get("SPACEBAR_YABAI") or shutil.which("yabai")
    if not executable:
        executable = next((path for path in ("/opt/homebrew/bin/yabai", "/usr/local/bin/yabai") if os.access(path, os.X_OK)), None)
    if not executable:
        raise FileNotFoundError("yabai is unavailable")
    client = Yabai(executable)
    store = NameStore(os.environ.get("SPACEBAR_NAME_STORE", str(Path.home() / "Library/Application Support/SpaceBar/space-names.json")))
    if arguments.capture:
        store.capture(client.snapshot()[1])
        print(json.dumps({"captured": len(store.load()["names"])}, ensure_ascii=False))
    else:
        client.journal.write("name_recovery_started")
        result = recover(client, store, stable_snapshot(client))
        client.journal.write("name_recovery_finished", result=result)
        print(json.dumps(result, ensure_ascii=False))


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        Journal().write("name_recovery_error", error=str(error))
        print("Space recovery: " + str(error), file=sys.stderr)
        sys.exit(1)
