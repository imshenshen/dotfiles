#!/bin/bash
# Read-only diagnostics after an install/upgrade: recovery state, Squirrel process,
# preference arrays and the last N minutes of IMK/TIS/Squirrel logs.
# Usage: bash collect_input_source_diag.sh [minutes]   (default 40)
# Writes ~/Desktop/squirrel-diag-<time>.txt; contains no dictionary or credential data.
set -uo pipefail
minutes="${1:-40}"
out="${HOME}/Desktop/squirrel-diag-$(date '+%H%M%S').txt"
app='/Library/Input Methods/Squirrel.app'
recovery="${HOME}/Library/Application Support/Squirrel/InstallationRecovery"
{
  echo "== host"; hostname; sw_vers -productVersion; date
  echo "== login"; last -3 "$(id -un)" | head -3
  echo "== build"; plutil -extract ReleaseVersion raw "${app}/Contents/Resources/LocalBuild.plist"
  ls -lid "${app}"
  echo "== processes"
  ps -axo pid,lstart,command | grep -E 'Squirrel|TextInputMenuAgent|TextInputSwitcher|imklaunchagent|Installer' | grep -v grep | cut -c1-180
  echo "== recovery state"; cat "${recovery}/state.json" 2>/dev/null; echo
  echo "== recovery log"; tail -5 "${recovery}/recovery.log" 2>/dev/null
  echo "== pre-install source"; cat "${recovery}/current-source.txt" 2>/dev/null || echo '(consumed)'
  echo "== HIToolbox"; defaults read com.apple.HIToolbox 2>/dev/null | grep -v -E 'AppleFnUsageType|AppleDictation'
  echo "== inputsources"; defaults read com.apple.inputsources 2>/dev/null
  echo "== logs (last ${minutes}m)"
  log show --last "${minutes}m" --style compact --predicate \
    'process == "Squirrel" OR process == "imklaunchagent" OR process == "TextInputMenuAgent" OR process == "SourceRecovery" OR eventMessage CONTAINS[c] "im.rime.inputmethod" OR eventMessage CONTAINS[c] "Squirrel_Connection" OR (subsystem == "com.apple.TextInput" ) OR eventMessage CONTAINS[c] "input source"' 2>/dev/null \
    | grep -v -E 'MobileGestalt|CoreSpotlight|corespotlight|BoardServices|FrontBoard|metal|xpc:connection\] .* (activating|invalidated)' | tail -400
} > "${out}" 2>&1
echo "Wrote ${out}"
