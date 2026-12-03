#!/usr/bin/env bash
# Runs the page probe on a Mac several times against one build, the way the
# CI job does with "optimise" on, and summarises the runs.
#
#   scripts/run_page_probe_local.sh --out DIR [--count 50000] [--skip Map] [--runs 3] [--sql] [--import-count 3000] [--app-args "-MomentsPhotoReplica NO"]
#
# Run it from a checkout (or worktree) of the commit to measure. It builds once
# (Debug with the Swift optimiser, as `optimise: true` on CI), then runs the
# probe --runs times under caffeinate and the CI watchdog. Each run leaves its
# report in DIR/run-N/page-report.txt with the power state before it in
# DIR/run-N/power.txt; DIR/summary.txt holds the medians
# (page_probe_summary.py --runs). Compare two builds with
#   python3 scripts/page_probe_summary.py --before OLD/run-*/page-report.txt --after NEW/run-*/page-report.txt
#
# --app-args passes launch arguments to the app on every launch, e.g.
# "-MomentsPhotoReplica NO" to measure one build without the photo replica.
#
# --sql adds one more run with Core Data's SQL log on, saved as DIR/sql/sql.log
# beside its report; the report names the main thread's id, so the queries the
# main thread ran can be picked out. The log slows every query: that run's
# stall numbers are not comparable and are left out of the summary.
#
# --import-count N (default 3000, 0 leaves it out) makes N camera-sized
# synthetic photo files once (scripts/make_synthetic_photo_folder.swift, kept
# in DIR/photo-folder-N) and each run ends with "folder import": a real
# Import Folder into a store of its own, then the face scan.
#
# Only a synthetic library is used, in the probe's own test store. The script
# refuses to start on battery (face scanning pauses there, so runs are not
# comparable) or while another xcodebuild runs (a second build on the Mac
# skews every number).
#
# Side effects on the Mac: the test build shares the real app's bundle id, and
# a UI-test launch clears saved filters and search. The script saves that
# app's preferences before it starts and puts them back when it ends (also on
# Ctrl-C). The CI watchdog it reuses stops any process named Moments when a
# run hangs, which is why it refuses to start while a Moments app is open.
# DIR must be new or empty, or hold an earlier run of this script.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
out=""
count=50000
skip="Map"
runs=3
sql=0
import_count=3000
allow_battery=0
app_args=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --out) out="$2"; shift 2 ;;
    --count) count="$2"; shift 2 ;;
    --skip) skip="$2"; shift 2 ;;
    --runs) runs="$2"; shift 2 ;;
    --sql) sql=1; shift ;;
    --import-count) import_count="$2"; shift 2 ;;
    --app-args) app_args="$2"; shift 2 ;;
    --allow-battery) allow_battery=1; shift ;;
    -h|--help) sed -n '2,38p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done
[[ -n "$out" ]] || { echo "give --out DIR" >&2; exit 2; }
[[ "$runs" =~ ^[1-9][0-9]*$ ]] || { echo "--runs must be a whole number, 1 or more" >&2; exit 2; }
[[ "$count" =~ ^[1-9][0-9]*$ ]] || { echo "--count must be a whole number, 1 or more" >&2; exit 2; }
[[ "$import_count" =~ ^[0-9]+$ ]] || { echo "--import-count must be a whole number" >&2; exit 2; }
marker=".page-probe-runs"
if [[ -d "$out" && -n "$(ls -A "$out")" && ! -f "$out/$marker" ]]; then
  echo "$out holds files this script did not write: give a new or empty folder" >&2
  exit 2
fi
mkdir -p "$out"
out="$(cd "$out" && pwd)"
touch "$out/$marker"

if pgrep -x xcodebuild >/dev/null; then
  echo "another xcodebuild is running; wait for it to finish (numbers measured beside a build are skewed)" >&2
  exit 3
fi
if [[ $allow_battery -eq 0 ]] && pmset -g batt | grep -q "Battery Power"; then
  echo "the Mac is on battery: connect power first (face scanning pauses on battery)" >&2
  exit 3
fi
if pgrep -x Moments >/dev/null; then
  echo "a Moments app is open: quit it first (it shares the test build's bundle id and steals focus)" >&2
  exit 3
fi

bundle_id="com.momentsphotomemory.Moments"
defaults_saved="$out/defaults-before.plist"
had_defaults=0
if defaults export "$bundle_id" "$defaults_saved" 2>/dev/null; then had_defaults=1; fi
log_pid=""
restore() {
  if [[ -n "$log_pid" ]]; then kill "$log_pid" 2>/dev/null || true; log_pid=""; fi
  if [[ $had_defaults -eq 1 ]]; then
    defaults import "$bundle_id" "$defaults_saved" || echo "could not restore $bundle_id preferences from $defaults_saved" >&2
  else
    defaults delete "$bundle_id" 2>/dev/null || true
  fi
}
trap restore EXIT
trap 'exit 130' INT TERM

derived="$out/DerivedData"
optimise=(SWIFT_OPTIMIZATION_LEVEL=-O SWIFT_COMPILATION_MODE=wholemodule GCC_OPTIMIZATION_LEVEL=s)
# Ad-hoc signing without the app's iCloud entitlements, as CI builds it.
signing=(CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=- MOMENTS_ENTITLEMENTS= MOMENTS_HARDENED_RUNTIME=NO)

cd "$repo_root"
echo "measuring $(git rev-parse --short HEAD) with $count synthetic photos, skipping '${skip}', $runs runs"
git rev-parse HEAD > "$out/commit.txt"
xcodegen generate --spec macos/project.yml
caffeinate -dimsu xcodebuild \
  -project macos/Moments.xcodeproj \
  -scheme MomentsUITests \
  -destination 'platform=macOS' \
  -derivedDataPath "$derived" \
  "${signing[@]}" "${optimise[@]}" \
  build-for-testing > "$out/build.log" 2>&1 || { tail -40 "$out/build.log"; exit 1; }

photo_folder=""
if [[ "$import_count" != 0 ]]; then
  photo_folder="$out/photo-folder-$import_count"
  if [[ ! -f "$photo_folder/.complete" ]]; then
    rm -rf "$photo_folder"
    swift scripts/make_synthetic_photo_folder.swift "$photo_folder" "$import_count" > "$out/photo-folder.log" 2>&1 \
      || { tail -20 "$out/photo-folder.log"; exit 1; }
    touch "$photo_folder/.complete"
  fi
fi
run_once() {
  local dir="$1" sql_debug="$2"
  rm -rf "$dir"
  mkdir -p "$dir"
  { date; pmset -g batt; } > "$dir/power.txt"
  cat "$dir/power.txt"
  log_pid=""
  if [[ "$sql_debug" == 1 ]]; then
    log stream --level debug --style compact --predicate 'process == "Moments"' > "$dir/sql.log" 2>&1 &
    log_pid=$!
  fi
  set +e
  TEST_RUNNER_MOMENTS_PAGE_DIR="$dir/pages" \
  TEST_RUNNER_MOMENTS_PAGE_STRESS_COUNT="$count" \
  TEST_RUNNER_MOMENTS_PAGE_SKIP="$skip" \
  TEST_RUNNER_MOMENTS_PAGE_SQL_DEBUG="$sql_debug" \
  TEST_RUNNER_MOMENTS_PAGE_APP_ARGS="$app_args" \
  TEST_RUNNER_MOMENTS_PAGE_IMPORT_FOLDER="$photo_folder" \
  caffeinate -dimsu python3 scripts/page_probe_watchdog.py \
    --page-dir "$dir/pages" \
    --diagnostics "$dir/diagnostics" \
    --launch-grace 600 --stale-heartbeat 180 --main-silent 240 --no-progress 900 \
    -- \
    xcodebuild \
      -project macos/Moments.xcodeproj \
      -scheme MomentsUITests \
      -destination 'platform=macOS' \
      -derivedDataPath "$derived" \
      -resultBundlePath "$dir/PageProbe.xcresult" \
      "${signing[@]}" "${optimise[@]}" \
      -only-testing:MomentsUITests/MomentsPageProbeUITests/testFirstImportAndPagesWithALargeLibrary \
      test-without-building > "$dir/test.log" 2>&1
  local status=$?
  set -e
  if [[ -n "$log_pid" ]]; then kill "$log_pid" 2>/dev/null || true; log_pid=""; fi
  if [[ -f "$dir/pages/page-report.txt" ]]; then
    cp "$dir/pages/page-report.txt" "$dir/page-report.txt"
  fi
  echo "run in $dir ended with status $status"
  return 0
}

for n in $(seq 1 "$runs"); do
  run_once "$out/run-$n" 0
done
if [[ $sql -eq 1 ]]; then
  run_once "$out/sql" 1
fi

reports=()
for n in $(seq 1 "$runs"); do
  [[ -f "$out/run-$n/page-report.txt" ]] && reports+=("$out/run-$n/page-report.txt")
done
if [[ ${#reports[@]} -gt 0 ]]; then
  python3 scripts/page_probe_summary.py --runs "${reports[@]}" | tee "$out/summary.txt"
else
  echo "no run produced a report" >&2
  exit 1
fi
