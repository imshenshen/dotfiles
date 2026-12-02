#!/bin/bash
set -euo pipefail
# Shared with SpaceBar: only this non-destructive recovery protocol is automatic.
SPACEBAR_RECOVERY_PROTOCOL=1

# Serialize recovery with cross-display binding. A rejected event must neither
# delete an active lock nor replay an old display topology later.
if [[ ${1:-} != --locked ]]; then
  /usr/bin/lockf -ks -t 0 "${SPACEBAR_BINDING_LOCK:-/tmp/spacebar-bindSpace-${UID}.lock}" /bin/bash "$0" --locked || {
    result=$?
    [[ $result -eq 75 ]] && exit 0
    exit "$result"
  }
  exit 0
fi

helper="$(cd "$(dirname "$0")" && pwd)/recoverSpace.py"
for python in /opt/homebrew/bin/python3 /usr/local/bin/python3 /usr/bin/python3; do
  if [[ -x "$python" ]]; then
    "$python" "$helper"
    # Label changes alone need not emit space_changed. Refresh the bar after
    # recovery, including a yabai restart with no user Space switch afterwards.
    for binary in /Applications/SpaceBar.app/Contents/MacOS/SpaceBar "$HOME/Applications/SpaceBar.app/Contents/MacOS/SpaceBar"; do
      if [[ -x "$binary" ]]; then "$binary" --notify || true; break; fi
    done
    exit 0
  fi
done
printf 'Space recovery requires Python 3.\n' >&2
exit 1
