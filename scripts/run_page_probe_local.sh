#!/usr/bin/env bash
# Runs the page probe on a Mac several times against one build, the way the
# CI job does with "optimise" on, and summarises the runs.
#
#   scripts/run_page_probe_local.sh --out DIR [--count 50000] [--skip Map] [--runs 3] [--sql]
#
# Run it from a checkout (or worktree) of the commit to measure. It builds once
# (Debug with the Swift optimiser, as `optimise: true` on CI), then runs the
# probe --runs times under caffeinate and the CI watchdog. Each run leaves its
# report in DIR/run-N/page-report.txt with the power state before it in
# DIR/run-N/power.txt; DIR/summary.txt holds the medians
# (page_probe_summary.py --runs). Compare two builds with
#   python3 scripts/page_probe_summary.py --before OLD/run-*/page-report.txt --after NEW/run-*/page-report.txt
#
# --sql adds one more run with Core Data's SQL log on, saved as DIR/sql/sql.log
# beside its report; the report names the main thread's id, so the queries the
# main thread ran can be picked out. The log slows every query: that run's
# stall numbers are not comparable and are left out of the summary.
#
# Only a synthetic library is used, in the probe's own test store. The script
# refuses to start on battery (face scanning pauses there, so runs are not
# comparable) or while another xcodebuild runs (a second build on the Mac
# skews every number).
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
out=""
count=50000
skip="Map"
runs=3
sql=0
allow_battery=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --out) out="$2"; shift 2 ;;
    --count) count="$2"; shift 2 ;;
    --skip) skip="$2"; shift 2 ;;
    --runs) runs="$2"; shift 2 ;;
    --sql) sql=1; shift ;;
    --allow-battery) allow_battery=1; shift ;;
    -h|--help) sed -n '2,22p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done
[[ -n "$out" ]] || { echo "give --out DIR" >&2; exit 2; }
mkdir -p "$out"
out="$(cd "$out" && pwd)"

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

derived="$out/DerivedData"
optimise=(SWIFT_OPTIMIZATION_LEVEL=-O SWIFT_COMPILATION_MODE=wholemodule GCC_OPTIMIZATION_LEVEL=s)
signing=(CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=-)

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

run_once() {
  local dir="$1" sql_debug="$2"
  rm -rf "$dir"
  mkdir -p "$dir"
  { date; pmset -g batt; } > "$dir/power.txt"
  cat "$dir/power.txt"
  local log_pid=""
  if [[ "$sql_debug" == 1 ]]; then
    log stream --level debug --style compact --predicate 'process == "Moments"' > "$dir/sql.log" 2>&1 &
    log_pid=$!
  fi
  set +e
  TEST_RUNNER_MOMENTS_PAGE_DIR="$dir/pages" \
  TEST_RUNNER_MOMENTS_PAGE_STRESS_COUNT="$count" \
  TEST_RUNNER_MOMENTS_PAGE_SKIP="$skip" \
  TEST_RUNNER_MOMENTS_PAGE_SQL_DEBUG="$sql_debug" \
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
  if [[ -n "$log_pid" ]]; then kill "$log_pid" 2>/dev/null || true; fi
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
