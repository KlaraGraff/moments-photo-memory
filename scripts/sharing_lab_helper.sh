#!/bin/bash
# Moments sharing lab helper (docs/sharing-lab.md).
#
# Runs inside a macOS user set aside for the lab, signed in to the Apple
# Account that plays one side (owner or partner). The lab script, running in
# the Mac owner's own user, asks it through files in the lab's shared folder
# to start Moments from a fresh library, to quit it, or to save its log.
#
#   bash /Users/Shared/MomentsLab/helper.sh install owner|partner
#       (once, in the test user: installs a login agent that runs `serve`)
#   bash /Users/Shared/MomentsLab/helper.sh uninstall
#
# Requests: <shared>/<role>/control/<name>.request; the answer goes to
# <name>.done, first line "ok" or "error: ...". A heartbeat in
# <shared>/<role>/helper.json says the user is logged in and listening.
# macOS's bash 3.2: no associative arrays or other bash 4 features.
set -u

SHARED="${MOMENTS_LAB_SHARED:-/Users/Shared/MomentsLab}"
BUNDLE_ID="com.momentsphotomemory.Moments"
LABEL="com.momentsphotomemory.sharing-lab-helper"
LAB_HOME="$HOME/Library/Application Support/Moments Sharing Lab"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

usage() {
  echo "usage: helper.sh install owner|partner | uninstall | serve owner|partner" >&2
  exit 2
}

check_role() {
  case "${1:-}" in
    owner|partner) ;;
    *) usage ;;
  esac
}

install_helper() {
  local role="$1" shared_owner me
  check_role "$role"
  shared_owner="$(stat -f %Su "$SHARED" 2>/dev/null || true)"
  me="$(id -un)"
  if [ -z "$shared_owner" ] || [ ! -f "$SHARED/helper.sh" ]; then
    echo "No lab folder at $SHARED yet: run 'sharing_lab.py setup' in your own user first." >&2
    exit 1
  fi
  if [ "$shared_owner" = "$me" ]; then
    echo "This is the user that runs the lab ($me). Install the helper in a user set aside for the lab." >&2
    exit 1
  fi
  if [ ! -w "$SHARED/$role" ]; then
    # The lab's next run (or `sharing_lab.py setup`) lets this user in.
    echo "Note: $me cannot write to $SHARED/$role yet; the lab lets it in on its next run."
  fi
  mkdir -p "$LAB_HOME" "$HOME/Library/LaunchAgents"
  # The app starts the lab only in a user that carries this mark.
  echo "$role" > "$LAB_HOME/lab-user"
  cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array><string>/bin/bash</string><string>$SHARED/helper.sh</string><string>serve</string><string>$role</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ProcessType</key><string>Background</string>
  <key>StandardOutPath</key><string>$LAB_HOME/helper.log</string>
  <key>StandardErrorPath</key><string>$LAB_HOME/helper.log</string>
</dict>
</plist>
EOF
  launchctl bootout "gui/$(id -u)/$LABEL" >/dev/null 2>&1 || true
  launchctl bootstrap "gui/$(id -u)" "$PLIST"
  echo "Moments sharing lab helper installed: this user plays the $role."
  echo "Switch back to your own user (Apple menu > your name); do not log this one out."
}

uninstall_helper() {
  launchctl bootout "gui/$(id -u)/$LABEL" >/dev/null 2>&1 || true
  rm -f "$PLIST" "$LAB_HOME/lab-user"
  echo "Moments sharing lab helper removed from $(id -un)."
}

app_pid() {
  pgrep -U "$(id -u)" -x Moments | head -n 1
}

quit_app() {
  osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
  local i=0
  while [ -n "$(app_pid)" ] && [ "$i" -lt 10 ]; do
    sleep 1
    i=$((i + 1))
  done
  pkill -U "$(id -u)" -x Moments >/dev/null 2>&1 || true
  echo "ok"
}

# Starts Moments from the lab's build with an empty library, settings and
# sync state, listening to this role's mailbox.
launch_app() {
  local role="$1" i=0
  quit_app >/dev/null
  if [ ! -d "$SHARED/build/Moments.app" ]; then
    echo "error: no build at $SHARED/build/Moments.app"
    return
  fi
  rm -rf "$HOME/Library/Application Support/Moments" "$LAB_HOME/originals" \
    "$HOME/Library/Saved Application State/$BUNDLE_ID.savedState" "$HOME/Library/Caches/$BUNDLE_ID"
  defaults delete "$BUNDLE_ID" >/dev/null 2>&1 || true
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/Moments.app"
  if ! ditto "$SHARED/build/Moments.app" "$HOME/Applications/Moments.app"; then
    echo "error: could not copy the build"
    return
  fi
  open -n -g -j "$HOME/Applications/Moments.app" --args -MomentsSharingLab "$SHARED/$role"
  while [ -z "$(app_pid)" ] && [ "$i" -lt 30 ]; do
    sleep 1
    i=$((i + 1))
  done
  if [ -z "$(app_pid)" ]; then
    echo "error: Moments did not start"
    return
  fi
  echo "ok"
}

# Saves the last minutes of the lab app's own log (by its process id, so
# no other copy of Moments on this Mac is read).
save_log() {
  local role="$1" minutes="${2:-30}" pid
  pid="$(app_pid)"
  mkdir -p "$SHARED/$role/logs"
  case "$minutes" in
    ''|*[!0-9]*) minutes=30 ;;
  esac
  if [ -z "$pid" ]; then
    echo "Moments is not running in $(id -un)" > "$SHARED/$role/logs/app.log"
  else
    log show --last "${minutes}m" --style compact --predicate "processIdentifier == $pid" \
      > "$SHARED/$role/logs/app.log" 2>&1 || true
  fi
  echo "ok"
}

serve() {
  local role="$1" box control request name argument result
  check_role "$role"
  box="$SHARED/$role"
  control="$box/control"
  while true; do
    mkdir -p "$control" 2>/dev/null || true
    printf '{"user": "%s", "role": "%s", "time": %s, "pid": "%s"}\n' \
      "$(id -un)" "$role" "$(date +%s)" "$(app_pid)" > "$box/.helper.tmp" 2>/dev/null \
      && mv -f "$box/.helper.tmp" "$box/helper.json"
    for request in "$control"/*.request; do
      [ -e "$request" ] || continue
      name="$(basename "$request" .request)"
      argument="$(cat "$request" 2>/dev/null || true)"
      rm -f "$request"
      case "$name" in
        launch) result="$(launch_app "$role" 2>&1)" ;;
        quit) result="$(quit_app 2>&1)" ;;
        logs) result="$(save_log "$role" "$argument" 2>&1)" ;;
        *) result="error: unknown request $name" ;;
      esac
      printf '%s\n' "$result" > "$control/.$name.tmp" && mv -f "$control/.$name.tmp" "$control/$name.done"
    done
    sleep 2
  done
}

case "${1:-}" in
  install) install_helper "${2:-}" ;;
  uninstall) uninstall_helper ;;
  serve) serve "${2:-}" ;;
  *) usage ;;
esac
