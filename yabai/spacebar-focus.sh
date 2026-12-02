#!/bin/bash
set -euo pipefail

case ${1:-} in
  --display) flag=--focus-display; kind=display; selector=${2:-} ;;
  --move-window) flag=--move-window; kind=window; selector=${2:-} ;;
  *) flag=--focus; kind=space; selector=${1:-} ;;
esac

# The native helper posts the intent before issuing the original yabai command.
# It also works without a running bar; no IPC acknowledgement delays switching.
if [[ -n ${SPACEBAR_EXECUTABLE:-} ]]; then
  binaries=("$SPACEBAR_EXECUTABLE")
else
  binaries=(/Applications/SpaceBar.app/Contents/MacOS/SpaceBar "$HOME/Applications/SpaceBar.app/Contents/MacOS/SpaceBar")
fi
for binary in "${binaries[@]}"; do
  # Older SpaceBar builds treat unknown flags as a GUI launch. Only invoke a
  # helper that explicitly supports this protocol, including on other machines
  # sharing the same skhd configuration.
  if [[ -x "$binary" && -f "${binary%/MacOS/SpaceBar}/Resources/focus-protocol-v1" ]]; then exec "$binary" "$flag" "$selector"; fi
done

# Preserve hotkeys on machines without SpaceBar installed.
if [[ $kind == window ]]; then exec yabai -m window --space "$selector" --focus; fi
exec yabai -m "$kind" --focus "$selector"
