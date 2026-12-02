#!/usr/bin/env python3
"""Install/update the current user's independent workspace recovery service."""
from pathlib import Path
import os
import plistlib
import shutil
import subprocess
import sys

home = Path.home()
directory = home / "Library/Application Support/SpaceBar"
logs = home / "Library/Logs/SpaceBar"
directory.mkdir(parents=True, exist_ok=True)
logs.mkdir(parents=True, exist_ok=True, mode=0o700)
script = Path(__file__).resolve().with_name("spaceGuardian.py")
label = "local.spacebar.guardian"
path = home / "Library/LaunchAgents" / (label + ".plist")
path.parent.mkdir(parents=True, exist_ok=True)
if path.exists():
    import datetime
    backup = directory / "Backups" / datetime.datetime.now().strftime("%Y%m%d-%H%M%S-guardian-install")
    backup.mkdir(parents=True, exist_ok=True)
    shutil.copy2(path, backup / path.name)
job = {"Label": label, "ProgramArguments": [sys.executable, "-B", str(script)], "RunAtLoad": True, "KeepAlive": True,
       "ThrottleInterval": 10, "ProcessType": "Background", "WorkingDirectory": str(script.parent),
       "EnvironmentVariables": {"PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"},
       "StandardOutPath": str(logs / "guardian.out.log"), "StandardErrorPath": str(logs / "guardian.err.log")}
with path.open("wb") as stream:
    plistlib.dump(job, stream)
path.chmod(0o600)
domain = "gui/" + str(os.getuid())
subprocess.run(["/bin/launchctl", "bootout", domain + "/" + label], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
subprocess.run(["/bin/launchctl", "bootstrap", domain, str(path)], check=True)
print("Installed " + domain + "/" + label)
