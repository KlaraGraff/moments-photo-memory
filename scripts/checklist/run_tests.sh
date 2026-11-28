#!/bin/bash
# Runs some MomentsMacChecklistUITests on the build from build-for-testing.
# Usage: run_tests.sh <name> <test> [<test> ...]
name=$1; shift
only=()
for t in "$@"; do only+=("-only-testing:MomentsUITests/MomentsMacChecklistUITests/$t"); done
export TEST_RUNNER_MOMENTS_CHECKLIST_FIXTURES="${TEST_RUNNER_MOMENTS_CHECKLIST_FIXTURES:-$RUNNER_TEMP/fixtures}"
export TEST_RUNNER_MOMENTS_CHECKLIST_WORK="${TEST_RUNNER_MOMENTS_CHECKLIST_WORK:-$RUNNER_TEMP/work}"
export TEST_RUNNER_MOMENTS_CHECKLIST_REPO="${TEST_RUNNER_MOMENTS_CHECKLIST_REPO:-$GITHUB_WORKSPACE}"
result="$RUNNER_TEMP/results/$name.xcresult"
rm -rf "$result"
xcodebuild -project macos/Moments.xcodeproj -scheme MomentsUITests -destination 'platform=macOS' \
  -derivedDataPath "$RUNNER_TEMP/DerivedData" -resultBundlePath "$result" \
  CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=- \
  "${only[@]}" test-without-building 2>&1 | grep -E "CHECKLIST|PHOTOS|Test Case|error:|failed|passed|\*\* TEST" | cut -c1-600
status=${PIPESTATUS[0]}
xcrun xcresulttool get test-results summary --path "$result" --compact > "$RUNNER_TEMP/results/summary-$name.json" 2>/dev/null
python3 - "$RUNNER_TEMP/results/summary-$name.json" "$name" > "$RUNNER_TEMP/results/failures-$name.txt" <<'PY'
import json, sys
try:
    summary = json.load(open(sys.argv[1]))
except Exception as e:
    print(f"{sys.argv[2]}: no summary ({e})"); sys.exit(0)
failures = summary.get("testFailures", [])
print(f"{sys.argv[2]}: {summary.get('passedTests')} passed, {summary.get('failedTests')} failed, {summary.get('skippedTests')} skipped")
for f in failures:
    print(f"  FAIL {f.get('testName')}: {(f.get('failureText') or '')[:1500]}")
PY
cat "$RUNNER_TEMP/results/failures-$name.txt"
exit $status
