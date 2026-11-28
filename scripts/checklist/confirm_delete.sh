#!/bin/bash
# Clicks Delete in the confirmation macOS shows when a tool deletes photos
# from the Photos library (throwaway hosted Mac only). Tries for 40 seconds.
for _ in $(seq 1 40); do
  result=$(osascript <<'OSA' 2>&1
tell application "System Events"
  repeat with p in (every process)
    try
      repeat with w in (every window of p)
        if exists (button "Delete" of w) then
          click button "Delete" of w
          return "clicked Delete in " & (name of p)
        end if
      end repeat
    end try
  end repeat
end tell
return "no dialog"
OSA
)
  echo "confirm-delete: $result"
  case "$result" in clicked*) exit 0 ;; esac
  sleep 1
done
exit 1
