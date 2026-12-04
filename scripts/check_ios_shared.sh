#!/usr/bin/env bash
set -euo pipefail

# Type-checks the app sources that the future iPhone app will share with the
# Mac app against the iOS SDK, so a Mac-only API cannot creep into them.
#
# The shared sources are listed in macos/ios-shared-sources.txt (one path per
# line, relative to macos/Sources/Moments; # starts a comment). MomentsCore is
# compiled for iOS first, straight from its sources, so the check does not
# depend on the package manifest's platform list.
#
# Usage (macOS with Xcode):
#   scripts/check_ios_shared.sh            check the listed files, fail on any error
#   scripts/check_ios_shared.sh --survey   type-check every app file for iOS and
#                                          print the errors per file (never fails)

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/.." && pwd)"
app="$root/macos/Sources/Moments"
core="$root/macos/MomentsCore/Sources/MomentsCore"
list="$root/macos/ios-shared-sources.txt"
mode="${1:-check}"

# MOMENTS_CHECK_PLATFORM=macos runs the same check against the macOS SDK, as a
# control: an error there is a problem of this script, not of iOS.
if [[ "${MOMENTS_CHECK_PLATFORM:-ios}" == "macos" ]]; then
  sdk="$(xcrun --sdk macosx --show-sdk-path)"
  target="arm64-apple-macos15.0"
else
  sdk="$(xcrun --sdk iphonesimulator --show-sdk-path)"
  target="arm64-apple-ios18.0-simulator"
fi
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

core_files=()
while IFS= read -r file; do core_files+=("$file"); done < <(find "$core" -name '*.swift' -print | sort)
echo "iOS check: compiling MomentsCore (${#core_files[@]} files) for $target"
xcrun swiftc -emit-module -parse-as-library -module-name MomentsCore -swift-version 5 \
  -sdk "$sdk" -target "$target" -emit-module-path "$work/MomentsCore.swiftmodule" \
  "${core_files[@]}"

app_files=()
if [[ "$mode" == "--survey" ]]; then
  # A missing module stops the type checker at the first file, so the survey
  # checks a copy in which `import AppKit` reads `import UIKit`: every use of
  # an AppKit-only type then shows up as its own error.
  mkdir -p "$work/app"
  (cd "$app" && find . -name '*.swift' -print) | while IFS= read -r rel; do
    mkdir -p "$work/app/$(dirname "$rel")"
    sed -E 's/^import (AppKit|Cocoa)$/import UIKit/' "$app/$rel" > "$work/app/$rel"
  done
  app="$work/app"
  while IFS= read -r file; do app_files+=("$file"); done < <(find "$app" -name '*.swift' -print | sort)
else
  while IFS= read -r line; do
    line="${line%%#*}"
    line="$(echo "$line" | xargs)"
    [[ -z "$line" ]] && continue
    if [[ ! -f "$app/$line" ]]; then
      echo "iOS check: $line is listed in ios-shared-sources.txt but does not exist" >&2
      exit 1
    fi
    app_files+=("$app/$line")
  done < "$list"
fi
echo "iOS check: type-checking ${#app_files[@]} app files for $target"

log="$work/typecheck.log"
status=0
xcrun swiftc -typecheck -continue-building-after-errors -parse-as-library -module-name Moments -swift-version 5 \
  -sdk "$sdk" -target "$target" -I "$work" -D DEBUG \
  "${app_files[@]}" >"$log" 2>&1 || status=$?

if [[ "$mode" == "--survey" ]]; then
  grep -E ': error: ' "$log" | sed -E "s#^$app/##" > "$work/errors.txt" || true
  echo "iOS survey: $(wc -l < "$work/errors.txt") errors"
  echo "--- errors per file"
  cut -d: -f1 "$work/errors.txt" | sort | uniq -c | sort -rn
  echo "--- all errors"
  cat "$work/errors.txt"
  exit 0
fi

if [[ $status -ne 0 ]]; then
  grep -E ': error: ' "$log" | sed -E "s#^$app/##" | head -80 >&2 || true
  echo "iOS check: the shared sources do not type-check for iOS (see above)." >&2
  echo "Wrap the Mac-only part in #if os(macOS), or take the file off macos/ios-shared-sources.txt." >&2
  exit 1
fi
echo "iOS check: ${#app_files[@]} shared files type-check for iOS"
