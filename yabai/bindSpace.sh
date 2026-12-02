#!/bin/bash
set -euo pipefail

# A kernel lock is released even after a crash. Keep its inode: a rejected
# invocation must never unlink another invocation's lock (or wait/replay focus).
if [[ ${1:-} != --locked ]]; then
  /usr/bin/lockf -ks -t 0 "${SPACEBAR_BINDING_LOCK:-/tmp/spacebar-bindSpace-${UID}.lock}" /bin/bash "$0" --locked || {
    result=$?
    [[ $result -eq 75 ]] && exit 0
    exit "$result"
  }
  exit 0
fi

config="${SPACEBAR_BINDING_CONFIG:-$HOME/.config/yabai/bindSpace.conf}"
[[ -f "$config" && ! -e /tmp/arrangeSpace.lock ]] || exit 0

trace_focus() {
  for binary in /Applications/SpaceBar.app/Contents/MacOS/SpaceBar "$HOME/Applications/SpaceBar.app/Contents/MacOS/SpaceBar"; do
    if [[ -x "$binary" ]]; then "$binary" --notify binding_focus "$1" >/dev/null 2>&1 || true; return; fi
  done
}

# Read data, not shell code. Match SpaceBar's parser; a malformed last assignment
# disables binding instead of falling back to a previous assignment.
assignment=$(sed -nE '/^[[:space:]]*(export[[:space:]]+)?binded_space[[:space:]]*=/p' "$config" | tail -n 1)
assignment=${assignment#*=}
pattern="^[[:space:]]*(\"([0-9,;[:space:]]*)\"|'([0-9,;[:space:]]*)'|([0-9,;]*))[[:space:]]*(#.*)?$"
[[ $assignment =~ $pattern ]] || exit 0
value="${BASH_REMATCH[2]}${BASH_REMATCH[3]}${BASH_REMATCH[4]}"
value=$(printf '%s' "$value" | tr -d '[:space:]')
[[ -n "$value" ]] || exit 0
groups=$(jq -cen --arg value "$value" '
  $value | split(";") | map(split(",") | map(tonumber))
  | select(all(.[]; length >= 2 and all(.[]; . > 0 and . == floor) and (unique | length) == length))
') || exit 0

# Some yabai versions return a truncated all-displays query. As in the native
# client, fall back to querying each display; never act on a partial snapshot.
query_spaces() {
  local data display chunk chunks="" index
  data=$(yabai -m query --spaces) || return 1
  if printf '%s' "$data" | jq -e 'type == "array" and length > 0' >/dev/null 2>&1; then
    printf '%s' "$data"
    return
  fi
  for ((index=1; index<=16; index++)); do
    if ! display=$(yabai -m query --displays --display "$index" 2>/dev/null); then
      [[ $index -gt 1 ]] || return 1
      printf '%s' "$chunks" | jq -cs 'add'
      return
    fi
    printf '%s' "$display" | jq -e --argjson index "$index" '.index == $index' >/dev/null || return 1
    chunk=$(yabai -m query --spaces --display "$index") || return 1
    printf '%s' "$chunk" | jq -e 'type == "array" and length > 0' >/dev/null || return 1
    chunks+="$chunk"$'\n'
  done
  return 1
}

topology() {
  jq -ce 'sort_by(.id) | map([.id, .index, .display, ."is-native-fullscreen"])' <<< "$1"
}

# A successful command can precede the actual macOS transition (or do nothing
# when yabai's scripting addition is unavailable). Only poll state; never retry
# the command. A topology change or an unrelated user focus cancels the pass.
wait_for_focus() {
  local desired=$1 previous=$2 state focused attempt
  for ((attempt=0; attempt<20; attempt++)); do
    [[ ! -e /tmp/arrangeSpace.lock ]] || return 1
    state=$(query_spaces) || return 1
    [[ $(topology "$state") == "$baseline" ]] || return 1
    focused=$(jq -er '[.[] | select(."has-focus")] | select(length == 1) | .[0].id' <<< "$state") || return 1
    if [[ $focused == "$desired" ]]; then return 0; fi
    [[ $focused == "$previous" ]] || return 1
    sleep 0.05
  done
  echo 'bindSpace: focus 未生效，已停止本次绑定联动。' >&2
  return 1
}

initial=$(query_spaces) || exit 0
baseline=$(topology "$initial") || exit 0
origin=$(jq -er '[.[] | select(."has-focus")] | select(length == 1) | .[0].id' <<< "$initial") || exit 0
origin_index=$(jq -er --argjson id "$origin" '.[] | select(.id == $id) | .index' <<< "$initial") || exit 0

# Exactly one unambiguous group, with one live non-fullscreen Space per monitor.
# Overlapping manual groups are paused too: they could otherwise fight each
# other through delayed space_changed events after the lock is released.
members=$(jq -cen --argjson groups "$groups" --argjson spaces "$initial" --argjson origin "$origin_index" '
  [$groups[] | select(index($origin))] | select(length == 1) | .[0] as $group
  | select(all($group[]; . as $member | [$groups[] | select(index($member))] | length == 1))
  | [$group[] as $index | $spaces[] | select(.index == $index)]
  | select(length == ($group | length))
  | select(all(.[]; .display > 0 and (."is-native-fullscreen" | not)))
  | select((map(.display) | unique | length) == length)
  | map(.id)
') || exit 0

expected_focus=$origin
changed=false
# One pass only: at most one focus per other display, then one return to origin.
for id in $(jq -r --argjson origin "$origin" '.[] | select(. != $origin)' <<< "$members"); do
  [[ ! -e /tmp/arrangeSpace.lock ]] || exit 0
  current=$(query_spaces) || exit 0
  [[ $(topology "$current") == "$baseline" ]] || exit 0
  focused=$(jq -er '[.[] | select(."has-focus")] | select(length == 1) | .[0].id' <<< "$current") || exit 0
  [[ $focused == "$expected_focus" ]] || exit 0
  # A visible partner requires no focus change, including delayed self-events.
  visible=$(jq -er --argjson id "$id" '.[] | select(.id == $id) | ."is-visible" | tostring' <<< "$current") || exit 0
  [[ $visible != true ]] || continue
  index=$(jq -er --argjson id "$id" '.[] | select(.id == $id) | .index' <<< "$current") || exit 0
  trace_focus "$index"
  yabai -m space --focus "$index" || exit 0
  wait_for_focus "$id" "$expected_focus" || exit 0
  expected_focus=$id
  changed=true
done

if $changed; then
  [[ ! -e /tmp/arrangeSpace.lock ]] || exit 0
  current=$(query_spaces) || exit 0
  [[ $(topology "$current") == "$baseline" ]] || exit 0
  focused=$(jq -er '[.[] | select(."has-focus")] | select(length == 1) | .[0].id' <<< "$current") || exit 0
  [[ $focused == "$expected_focus" ]] || exit 0
  index=$(jq -er --argjson id "$origin" '.[] | select(.id == $id) | .index' <<< "$current") || exit 0
  trace_focus "$index"
  yabai -m space --focus "$index" || exit 0
  wait_for_focus "$origin" "$expected_focus" || exit 0
  # Drain immediate notifications while still holding the lock. Later events
  # see all partners visible and issue no commands.
  sleep 0.1
fi
