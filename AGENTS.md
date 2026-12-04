# Moments · rules for coding agents

This file is the **only** place repository rules live. Change a rule by redesigning the section it belongs to and updating this file in the same change; do not add patches elsewhere (no second rules file, no progress board). Progress, plans and status belong to the project threads and their checklists, not to the repository.

## Project

Moments is a private macOS app for two people to organize photos, places and shared memories. macOS only; no Windows support.

- The app is a **native SwiftUI app** in `macos/` (macOS 15+, SwiftData, Vision and a bundled SFace model for faces, MapKit, PhotoKit; CloudKit sharing of chosen trips with one partner, sync layer in `MomentsCore/Sync`).
- The web prototype in `src/` is an interaction reference only: do not embed it in the app or extend it. Never hand-edit `dist/`; it is generated.
- A cloud sandbox can run Python, Node, the privacy check and the `MomentsCore` package tests (Linux). It cannot build the Swift app; the GitHub macOS runner does that.
- The owner's Mac runs a newer macOS than the GitHub runner and has no Apple Intelligence, so some problems appear only there. Reproduce on the runner first; if that is impossible, say the fix is a guess and put the check on the owner's handover list (see Verification).

## Who decides

- **The owner decides product questions**: adding or removing features, visible UI style and interaction trade-offs, any user-visible text (even one word), defaults, and what data leaves the device (for example what an AI feature sends). Test: would the owner notice it and possibly disagree? If so, ask. Ask once, with a recommendation.
- **Everything else is technical** (bug fixes, optimizations, refactors, tests, CI and workflow changes) and goes ahead once evidence and checks pass. Never ask "can I merge?" for these.
- Never invent a product-level acceptance threshold (for example a performance target). Propose one with evidence and let the owner confirm it.
- If a request can be read two ways, start on the most likely reading and say which one you chose.

## Threads and work split

- The project coordinator talks with the owner and starts threads with a brief: the owner's words, done criteria, background and hard limits. Threads message each other only when their work depends on each other.
- A large request gets a planning thread first. The planning thread only plans. The plan is split into work packages that do not overlap (different screens, files or modules); each package gets its own thread and branch. Cloud threads have no fixed limit: open another whenever its work is independent. Before opening one, compare its files with every open PR and every working thread; if they would change the same files or the same PR, queue it behind that thread instead. Never give one module to two threads at once.
- Sessions on the owner's Mac (started by the coordinator; cloud threads reach them only through it): at most 3 at a time, so one can stay free for the owner's own requests. Only one at a time runs anything that opens a window or measures speed (UI tests, the page probe, timing runs), because the Mac runs one UI test at a time and a second build skews the numbers; the others do only work that opens no window, and pause builds while a measurement runs. While the owner is using the Mac, nothing takes the foreground.
- Model and effort when starting a thread: lookups, checks and setup guidance: Sonnet 5.5 medium; documentation and copy: Sonnet 5.5 high; ordinary bug fixes and small features: Opus 5.5 medium; cross-module work, performance, algorithms and planning: Opus 5.5 xhigh. A mixed task takes the highest tier it needs. The independent review (see Review) is a separate job at Opus 5.5 high. Do not use Fable unless the owner names it.
- After a thread's PR merges, reset its branch to the latest `main` before the next PR on that branch.
- Each thread writes, tests and checks its own code; work is not handed to coding agents or services outside the project. Should any outside service ever see project content, it may only receive what is already in this public repository: never photos, EXIF, GPS, real paths, Apple Photos data, personal memories or credentials, and never gitignored files such as `macos/Config/Local.xcconfig`.

## Pull requests

- Every PR is based on `main`. Never base a PR on another PR's branch, and there is no integration or "assemble the preview" thread.
- Keep PRs small, one concern each. When two PRs touch the same file, whoever merges second merges `main` into the branch and resolves the conflict.
- Split a PR that mixes fixes with a product decision, so the fixes can merge while the decision waits.
- Open the PR as a **draft** while iterating: drafts get only the fast Linux checks. Mark it ready once Linux is green and your own checks have run; that starts the Mac checks, once per push (see CI).
- **Right after opening a PR, subscribe to its activity (`subscribe_pr_activity`) and end the turn.** CI results, reviews and merge conflicts wake the thread. Never sleep, poll, or schedule a "check CI every few minutes" routine. A scheduled check-in is only for something time-based that no event announces; space such check-ins further apart each time and stop after a few with no change.
- Tell the owner about a PR at most twice: when it is up, and when it needs them. Fixes in between go on the checklist.
- A PR that has no checks yet, or whose checks are skipped, is not green. Never claim a check passed when it was skipped.

## Merging

- The author thread squash-merges its own PR once every check is green on the head commit and its self-test passed, then tells the owner. Use the PR title with its number as the commit title.
- Before merging confirm that every workflow whose `paths` list matches the PR's files (see CI) finished successfully on the head commit **after** the PR was marked ready, and that `main`'s latest batch is not red (the `batch-checks` status on `main`'s commits). A workflow whose paths the PR does not touch never starts and is not waited for; one that started and skipped its job is not green.
- PRs that wait for the owner: anything that is a product decision (see Who decides) and any release step.
- **Docs-only small edits** (this file, comments, notes): run the privacy and whitespace checks locally, then push straight to `main`; no PR.
- Red CI: first check whether `main` is red too (its latest batch, see CI). If so, fix `main` in its own small PR instead of working around it. Otherwise the author reads the log, fixes and pushes until green.
- A job that died before any test ran (checkout, install, runner loss) may be re-run once ("Re-run failed jobs"). A second failure is real.
- Never skip, disable or quarantine a test to get green; never push an empty commit or close and reopen a PR to re-run CI; never rewrite history on someone else's branch.
- Tagging and releases always need the owner's go-ahead (see Releases).

## Review

Default quality comes from the author's self-test plus CI. An extra independent review by Opus 5.5 at high effort is required before merging only for schema or migration changes, cross-module changes, performance work, and CI or workflow changes; there is no other review tier. The reviewer is read-only: it checks the diff against `main`, the acceptance criteria, the privacy rules and the named tests, reports findings with file and line references (most severe first), lists missing tests and risks, and ends with exactly one verdict: `APPROVED` or `CHANGES_REQUESTED`.

## CI

| Workflow | Runs on | When | What |
|---|---|---|---|
| `linux.yml` | ubuntu | every push to a PR (drafts included) and to `main` | `swift test` for the `MomentsCore` package; prototype build, Node checks, privacy check, whitespace check |
| `macos.yml` | hosted Mac (or the owner's Mac, see the `MAC_RUNNER` switch) | ready (non-draft) PRs that touch `macos/`, the bundled demo seed, or a script or check it runs (its `paths` list), and `main` in batches | app build + `MomentsTests`, UI test compile, `MomentsCore` tests (also on an iPhone simulator when the package or the workflow changed, and on manual runs), Apple Photos bridge checks, translation check |
| `ui-tests.yml` | hosted Mac (or the owner's Mac, as above) | ready PRs that touch what the app is built from, the UI tests, their fixtures or core list (its `paths` list; not the package's own tests), and `main` in batches | PRs: the core list in `scripts/ui_core_tests.txt`; `main`: the whole UI suite with synthetic data |
| `main-batch.yml` | ubuntu | every merge to `main`, when a `main` run of `macos.yml` or `ui-tests.yml` ends, hourly as a fallback, or by hand with `force` | closes the last batch (status `batch-checks` on its commit: pending, then success or failure; a red batch fails this job) and starts the next on `main`, `macos.yml` and the whole UI suite, each only when its own path filter matches: once 3 merges are waiting, or the oldest has waited 3 hours (up to about 4, as it checks hourly, and longer while the previous batch still runs); one batch at a time (`scripts/main_batch_gate.py`) |
| `mac-health.yml` | the owner's Mac | every 15 minutes | a 256 KB download test that tells `mac-route.yml` whether Mac jobs may use the owner's Mac. Not a PR check |

- A new push cancels the older run of the same PR, so each PR head is checked once.
- Each Mac workflow starts only for the files it can be affected by. When a workflow starts depending on a new file outside `macos/` (a script, fixture or check), add that file to its `paths` list in the same change; when unsure whether a file matters, list it. GitHub filters on only the first 300 changed files: on a bigger PR that touches `macos/`, check that the Mac runs started.
- **`main` is checked in batches, not after every merge:** each PR already passes the Mac build, unit tests and core UI tests before it merges, and the hosted Macs are shared with every open PR. Nobody is mailed when a batch fails (the bot starts it), so the `batch-checks` status on `main` is where a red batch shows. A red batch blocks further merges until it is located; when it died before any test ran or the failure is not reproducible, re-run its failed run once (as for a PR), and the next hourly check turns it green if the re-run passes. Otherwise locate it: run the failing check on the merges in between, halving the range each time (dispatch on your own branch reset to that commit, or on the owner's Mac at night), then fix it in its own small PR.
- **High-risk PRs run the whole UI suite themselves** and never wait for a batch: stored data and its migrations (any file declaring a SwiftData `@Model`, `Models.swift`, `Schema*.swift`, `AppIdentityMigration.swift`), sharing and the sync format (`Sharing/`, `MomentsCore` `Sync/`, the CloudKit schema), backups and the stores they carry, the app's identity and signing (`Signing.xcconfig`, `Moments-Info.plist`, entitlements, `scripts/release_mac.sh`), and a version bump. `ui-tests.yml` picks the whole suite for these on its own; keep its trigger paths covering them.
- For a quick UI probe, dispatch `ui-tests.yml` by hand with `only_testing` (for example `MomentsUITests/MomentsUITests/testDoubleClickRenamesATripInPlace`). Manual runs are never cancelled.
- The log API returns only about the last 5,000 lines: look for the `FAILURES-BEGIN`/`FAILURES-END` block, and rerun a single test with `only_testing`. Artifact zips may fail to download.
- Logic that needs no AppKit, SwiftUI, SwiftData, CoreGraphics or ImageIO belongs in the `MomentsCore` package (`macos/MomentsCore`) with its tests there, so Linux checks it in minutes. Guard any Apple-only API in the package with `#if canImport(...)`.
- Cache every download or build that CI repeats (tools, packages, build products, test fixtures), keyed by runner OS plus the hash of the lock file or tool version, with restore keys. Never cache signing or release outputs. A new cache is accepted after two runs where the second hits the cache, with both times in the PR.
- **The owner's Mac as a runner.** It is a self-hosted runner (labels `self-hosted, macOS, ARM64, maple-mac, moments-photo-memory-mac`; account `macci`, no sudo or Homebrew; shared with other repositories, see below). The repository variable `MAC_RUNNER` switches the `macos.yml` job and `MAC_UI_RUNNER` the UI smoke suite: `self` sends it there, `hosted` or unset to GitHub's Macs; a manual run's `runner` input (`self`/`hosted`) overrides them. UI tests there failed at start with "Can't authenticate off console" (12-04): the runner account is not the user at the screen. Lantern's install command now grants it (developer mode, `macci` in `_developer`, UI automation without a password); once the owner has run it, check with a manual `ui-tests.yml` run with `runner: self`, report the result to Lantern's thread, and only then ask the owner to set `MAC_UI_RUNNER` to `self`. Pull requests from forks never go there: the route refuses them, but a fork can edit workflows, so what enforces it is the guard on the Mac (and GitHub's approval step for fork workflows). The page probe stays on GitHub's Macs unless a manual run asks for `self`, because earlier probe results were measured there. On that Mac the build folders live in `~/ci/moments-photo-memory` outside the checkout, and the Actions build caches are skipped. It runs a newer macOS and Xcode than GitHub's Macs, so a test that fails only there may be environmental: rerun it on a hosted Mac (`runner: hosted`) before blaming the change. The Mac is shared with Lantern and XL_Translator under one set of rules kept in the Lantern repository (`scripts/mac-runner/`, `docs/guide/mac-runner.md`); follow those, and never change its guard or add a separate switch here. `mac-route.yml` and `mac-health.yml` are copies of Lantern's (12-04, from its PR #245): this repository uses only its own copies, never Lantern's files across repositories, so Lantern's progress never blocks ours; when Lantern announces a rule change, copy it here, and change nothing in the logic on our own. Where a job runs is decided by `mac-route.yml` (the "Pick the Mac" job): maple's Mac only when the switch is `self` and `mac-health.yml` (every 15 minutes, a 256 KB download test on that Mac, a failed test cancels its own run) passed within the last hour (before any probe has run on `main`, the switch alone decides); GitHub's Macs otherwise, and back by themselves once a probe passes. The switches stay the master off: `hosted` forces GitHub. The choice is made when the run starts: a job already queued or running on the Mac when it goes down stays there, so use "Re-run all jobs" ("Re-run failed jobs" keeps the old pick); a failure in "Set up job" or a job that never started is not a test failure. The guard gives a job the whole Mac by default (windows, UI tests, simulators). A job that opens no window may share it with one other job by an id starting `shared-` (keep the check name with `name:`); `native` stays exclusive, because `MomentsTests` run inside the app. `timeout-minutes` includes the wait in the Mac's queue, so keep it at 60 or more there. To run something by hand on that Mac, wrap it in `mac-ci-turn <command>`. Threads cannot change repository variables (the cloud proxy refuses, and so does the owner's Mac without the owner). Never change the runner's files on the Mac; signing and release builds never run there through CI.
- Hosted Macs are scarce: no extra macOS jobs or workflows without a reason; prefer adding steps to `macos.yml`. A temporary switch to another runner image to reproduce a problem is fine; switch back afterwards.
- CI builds without signing. Signing and packaging happen locally on the Mac with `scripts/release_mac.sh` (Developer ID, optional notarization, arm64 only; `--dry-run` prints the plan). Entitlements and the hardened runtime are off in committed builds, because CI signs UI-test builds ad hoc and macOS kills an ad-hoc app that claims iCloud; the script and `Local.xcconfig` turn them on. Developer credentials stay in the Mac's keychain and the gitignored `Local.xcconfig`.
- The bundle identifier `com.momentsphotomemory.Moments` and the iCloud container `iCloud.com.momentsphotomemory.Moments` are registered with Apple and final; never rename them. Code reads the container from the Info.plist key `MomentsCloudKitContainerIdentifier`.
- The container's Production CloudKit schema is `macos/Config/CloudKitSchema.ckdb`, generated from `SyncSchema.swift` by `scripts/cloudkit_schema.py` and checked in CI. Production only grows: a type or field can be added, never removed or retyped. A change to `SyncSchema.swift` regenerates the file, imports it into Development (CloudKit Console › Import Schema) and is deployed to Production with the owner's go-ahead before any build that writes it ships.

## Verification before handing over

Every check runs in the cheapest, fastest place that can prove it, and moves to a later tier only when the earlier one truly cannot. Cloud threads cannot reach the owner's Mac themselves; work for it goes through the coordinator to the Mac sessions (see Threads and work split).

1. **The thread's own cloud container (default, no queue):** the `MomentsCore` package tests (`swift test`), the web prototype and Node checks, the privacy and repository checks, scripts and their tests. New logic goes into `MomentsCore` so that it is checked here.
2. **GitHub hosted Mac (on demand):** whatever needs AppKit, SwiftUI, SwiftData, Vision, MapKit or PhotoKit: the app build, `MomentsTests`, the UI suite on synthetic data, the Release build and its architecture check, translations. The app ships for macOS on Apple silicon only, so `macos-latest` covers every shipped platform.
3. **Sessions on the owner's Mac (through the coordinator, see Threads and work split):** what needs a real Mac of the owner's kind but not the owner in person: page-probe and timing runs (at night, when it is the checking machine), the large map, UI or unit tests when the hosted Macs are stuck in a queue. Nothing there opens a window while the owner is using the Mac.
4. **The owner's handover list (only what no runner can do):** the real Photos library and real user data, signing and notarization with `scripts/release_mac.sh`, real CloudKit sharing between two Apple IDs, upgrading a copy of the real store before a release, and problems seen only on the owner's newer macOS. Before an item goes on the list, try a substitute (synthetic data, a runner, a simulated service); it goes on the list only when none can prove it.

- The handover list goes to the owner through the coordinator in batches: once five items are waiting, not one at a time. **A release build never starts while any handover item is pending:** when the owner asks for a new release, send the whole pending list first, however short, and build only after every item has passed. Each entry says what tiers 1 to 3 already verified, with a link to the run or PR as evidence; the check itself, written so the owner can mark it pass or fail; and where any file it needs is.
- A build or static check alone is not verification. Run at least one test that exercises the change (`swift test`, XCTest, or a UI test on the runner) and name it in the PR. Docs-only changes are exempt; run the privacy check instead.
- State plainly what you did not run, why, and what could break. "Should be fine" is not verified. Never say something got faster without a before/after measurement.
- Test data is public or synthetic. The owner's photos, EXIF, places and memories never go to the runners or any other outside service (see Privacy).
- Tests never take over a screen (UI tests run on the runner, or on the owner's Mac only while the owner is away from it; unit-test hosts open no windows) and never read or write the real store, settings or the app's Application Support folder; use in-memory stores or temporary directories.
- When fixing a UI bug, check every screen the change touches, not only the one reported. When the same kind of bug shows up a second time, fix the shared mechanism and sweep all screens.
- Design and test for a first import of 20,000 to 50,000 photos, not only a few thousand.

## Bug reports

The owner's description is a hint for locating the bug, not a diagnosis. If what or where is unclear (which screen, which control, when), ask briefly; do not guess click positions. If the bug is hard to describe (flashes, jitter, timing, visual glitches), reproduce it on the runner and confirm the cause with evidence (test output, logged values, recorded frames) before fixing, then show the same check passing after the fix. Do not fix on a guess and do not ask the owner to diagnose. Do not state why something is slow or failing until the cause is checked.

## Performance work

- Evidence first: finish the measurement harness and record each phase before choosing fixes. Suspects (loading every photo at once, database queries or image decoding on the main thread, grids without on-demand loading, whole-page recomputation on every change, background work after import saturating the main thread) are directions, not conclusions.
- The page probe measures, on synthetic libraries of 5,000, 20,000 and 50,000 items: first import, post-import work, the large map, Chapters, Library, viewer open/close, chapter open/close, repeat navigation, one person's photos, a Library search (pasted and typed), and the refresh after a memory is written. Each report gives ready time, longest main-thread stall, count of stalls over 100 ms, main-thread busy time, memory and a stack sample.
- Each performance fix carries a focused test and the independent review, and fixes the shared mechanism when the same slowness appears on several pages. It merges once its unit tests and core UI tests pass; speed is measured in batches: after every 3 to 5 merged performance PRs, one before/after page-probe run on `main` (batch before against batch after). Only when the batch is slower are its PRs measured one by one. A high-risk change (for example opening a copy of the real store) is measured on its own before merging.
- Page-probe and timing runs go to the owner's Mac at night (it is the checking machine then), not to the hosted Macs, which the PRs need; the large map is measured only there. A hosted-Mac probe is for when the owner's Mac is unavailable.
- The responsiveness threshold is the owner's decision (see Who decides).

## People and iCloud

- People prominence follows Apple Photos' actual behavior as far as it can be observed or is publicly documented; do not invent a ranking rule from a phrase like "main people". Observation notes and screenshots of the owner's library stay outside the repository.
- Original photos are downloaded from iCloud only when the owner opens a large view or plays a video. Face scanning, burst detection and every other background job use only images already on the device. Missing a very small face is an accepted cost.
- Face-scanning changes live in one task at a time; two implementers never edit them concurrently.

## Preview for the owner

Cloud threads build on the owner's Mac only through its sessions (see Threads and work split), and install into /Applications only when the owner asks for the build. The owner gets a signed build when a release is ready (see Releases); what they should check on it goes on the handover list (see Verification).

## Data compatibility

- Every schema change ships a migration and a test that opens a store from the previous schema with data in it.
- A store that cannot be opened is never deleted or overwritten. Copy it to a timestamped backup path, start a usable store, and tell the user where the backup is.
- Before a release, upgrade a copy of the previous version's real store on the Mac (never the original). This is an item on the owner's handover list.

## Privacy (hard rules)

- Never commit photos, videos, previews, EXIF, real GPS, real place history, real paths, Apple Photos data, pairing tokens, credentials or personal memories. The repository is public (only to use free hosted Macs): add no README, description or topics.
- API keys live only in the Keychain, never in code, docs or logs.
- Personal data lives only in gitignored `private-data/`, `dist/` or the app's Application Support folder on the Mac.
- `demo/sample-data.json` stays synthetic (`kind: synthetic-demo-only`, coordinates near 0,0). Tests and scale measurements use synthetic data.
- When adding a new file type or folder, extend the allowlist in `scripts/check_privacy.py` narrowly.
- Do not put personal details about the owner or their partner in repository files.

## UI

- Follow `docs/ui-quality-principles.md`, adapted to native macOS conventions. New screens and sheets use the shared Paper design layer in `macos/Sources/Moments/Design/Paper.swift` (tones, text field style, sheets, form labels, motion).
- The interface is locked to light appearance. Check every UI change at a small window (about 900×600) as well as a large one. When space is tight show icons only, otherwise icon and label.
- Every user-visible string needs German and Chinese (Simplified) as well as English. Add them with `scripts/add_translations.py`; the translation check in `macos.yml` fails on any string missing de or zh-Hans.
- **Big UI changes need a mock-up before implementation.** Make a single-file static HTML sample (synthetic data only, no build step) that shows the states that matter: empty, loading, normal or expanded, and any dangerous confirmation. Show it to the owner and implement after they agree. Big means any of: a new screen, sheet or panel; a changed layout or navigation structure; a new interaction pattern (gesture, drag, multi-step flow); or a change to how a whole page looks. Small means no mock-up: bug fixes, spacing or alignment, wording of existing strings (still the owner's call, see Who decides), icon swaps, moving one control within the same container, and adding a state to an existing view in the existing style. When unsure, treat it as small if the owner can judge it from one screenshot after the fact, otherwise as big.
- Respect reduced motion. Never lose user input, memories, tags or filter state on view switches.

## Before marking a PR ready

```sh
swift test --package-path macos/MomentsCore   # if you have a Swift toolchain
python3 -m unittest discover -s tests          # builds dist/ first
for f in tests/check-*.mjs; do node "$f" || exit 1; done
python3 scripts/check_privacy.py
git diff --check
```
On a Mac, also `python3 tests/check-apple-host.py` and `python3 tests/check-apple-bridge.py`. Swift app code is verified by `macos.yml` and `ui-tests.yml`; a Linux sandbox cannot build it. The app build command used by CI is `xcodegen generate --spec macos/project.yml` followed by `xcodebuild -project macos/Moments.xcodeproj -scheme Moments -destination 'platform=macOS' -derivedDataPath macos/.derivedData CODE_SIGNING_ALLOWED=NO build test`.

## Releases

- Tagging and publishing need the repository owner's explicit go-ahead for each step.
- No release build while any item on the owner's handover list is pending (see Verification).
- Version: bug-fix releases bump the third number, features the second, a change in what the app fundamentally is the first.
- Release notes are written for the app's two users in plain language, Chinese first, each item one or two sentences saying what it was like before and what it is like now. No implementation details; leave out problems introduced and fixed within the same cycle; merge pure UI polish into one line. State signing and notarization from the actual build, never copied from the previous release.

## Working with the owner

- Reply in concise Chinese, lead with the outcome, and say what is done, in progress, and waiting on the owner. Keep long material in a file.
- Preserve originals and unrelated work; start file organization read-only.
- Release tags, publishing, and any external write need explicit owner approval.
