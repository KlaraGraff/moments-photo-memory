# Moments · rules for coding agents

This file is the **only** place repository rules live. Change a rule by redesigning the section it belongs to and updating this file in the same change; do not add patches elsewhere (no second rules file, no progress board). Progress, plans and status belong to the project threads and their checklists, not to the repository.

## Read first

| Before you change | Read | Checked by |
|---|---|---|
| anything: where it lives, which shared path it must use | `docs/architecture.md` | `scripts/check_docs.py`, `scripts/check_design.py` |
| a screen, sheet or control, or how anything looks | UI below, `docs/ui-quality-principles.md`, `macos/Sources/Moments/Design/Paper.swift` | `scripts/check_design.py`, `scripts/check_tour.py`, the UI tests |
| how anything moves | `docs/design/motion.md` (tempos, numbers, each scene, Reduce Motion), UI below, `Motion` in `macos/Sources/Moments/Design/Paper.swift`, `macos/MomentsCore/Sources/MomentsCore/Design/MotionTempo.swift` | `scripts/check_docs.py`, `scripts/check_design.py`, the UI tests |
| user-visible text | `docs/design/copy.md` (names, glossary, punctuation), UI below, `scripts/add_translations.py` | `scripts/check_design.py`, `scripts/check_localization.py` |
| stored data or a migration | Data compatibility below, `macos/Sources/Moments/Models.swift` | the whole UI suite (see CI) |
| sharing or sync | `docs/sharing-lab.md`, the sharing rows of `docs/architecture.md` | the sharing lab (see Verification) |
| speed | Performance work below | the page probe |
| a file the iPhone app will share | `macos/ios-shared-sources.txt` | `scripts/check_ios_shared.sh`, `scripts/check_design.py` |
| CI or a workflow | CI below | `scripts/check_docs.py` |
| what may leave the device | Privacy below | `scripts/check_privacy.py` |
| a document | Docs and design checks below | `scripts/check_docs.py` |
| a release | Releases below | `scripts/preflight.py`: every check, and an overview image of every page and sheet |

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
| `guard.yml` | ubuntu | every PR (drafts included) when it is opened, pushed, marked ready or its description is edited, and every push to `main` | in seconds: `scripts/check_docs.py`, `scripts/check_design.py` and `scripts/check_tour.py` (see Docs and design checks) |
| `macos.yml` | the owner's Mac, parallel lane (see below); the daily check on GitHub's macOS 15 image | ready (non-draft) PRs that touch `macos/`, the bundled demo seed, or a script or check it runs (its `paths` list), and `main` in batches | app build + `MomentsTests`, UI test compile, `MomentsCore` tests (also on an iPhone simulator when the package or the workflow changed, and on manual runs), Apple Photos bridge checks, translation check; the daily check (`daily_check`) runs only what can differ on another macOS: `MomentsTests` (without the app icon's tests: that build leaves the icon out), the `MomentsCore` tests and the Apple Photos checks; main's batch does not start it yet (see `main-batch.yml`) |
| `ui-tests.yml` | the owner's Mac, window lane (see below); the daily check on GitHub's macOS 15 image | ready PRs that touch what the app is built from, the UI tests, their fixtures or core list (its `paths` list; not the package's own tests), and `main` in batches; the release tour only by hand | PRs: the core list in `scripts/ui_core_tests.txt`; `main`: the whole UI suite with synthetic data, as two window jobs of about 25 minutes (the `MomentsUITests` class, then every other class), after an ubuntu job picks the tests; the daily check (`daily_check`, only on GitHub's Macs): the core list with the app keeping the Release build's defaults (the photo replica off); suite `tour`: the release tour on a GitHub Mac, every page and sheet in Chinese and English laid out on one overview image per language (see Releases) |
| `mac-heartbeat.yml` | the owner's Mac, parallel lane | every 15 minutes, or by hand | downloads 256 KB from GitHub's action host; Mac jobs read it to decide between the owner's Mac and GitHub's Macs (`scripts/mac_pick.py`) |
| `mac-rescue.yml` | ubuntu | every 15 minutes, or by hand | while the owner's Mac is unreachable, cancels and re-runs runs whose Mac job has waited 20 minutes, so they go to GitHub's Macs |
| `main-batch.yml` | ubuntu | every merge to `main`, when a `main` run of `macos.yml` or `ui-tests.yml` ends, hourly as a fallback, or by hand with `force` | closes the last batch (status `batch-checks` on its commit: pending, then success or failure; a red batch fails this job) and starts the next on `main`, `macos.yml` and the whole UI suite, each only when its own path filter matches: once 3 merges are waiting, or the oldest has waited 3 hours (up to about 4, as it checks hourly, and longer while the previous batch still runs); one batch at a time (`scripts/main_batch_gate.py`). About once a day (20 hours after the last), a batch that starts `ui-tests.yml` also runs its daily check on GitHub's macOS 15 image, the oldest macOS the app supports, and waits for it too: runs titled "Daily check on macos-15". `macos.yml`'s daily check joins (`DAILY_STARTED` in the script) once every unit test passes on macOS 15; until then it runs only by hand |

- A new push cancels the older run of the same PR, so each PR head is checked once.
- Each Mac workflow starts only for the files it can be affected by. When a workflow starts depending on a new file outside `macos/` (a script, fixture or check), add that file to its `paths` list in the same change; when unsure whether a file matters, list it. GitHub filters on only the first 300 changed files: on a bigger PR that touches `macos/`, check that the Mac runs started.
- **`main` is checked in batches, not after every merge:** each PR already passes the Mac build, unit tests and core UI tests before it merges, and the hosted Macs are shared with every open PR. Nobody is mailed when a batch fails (the bot starts it), so the `batch-checks` status on `main` is where a red batch shows. A red batch blocks further merges until it is located; when it died before any test ran or the failure is not reproducible, re-run its failed run once (as for a PR), and the next hourly check turns it green if the re-run passes. Otherwise locate it: run the failing check on the merges in between, halving the range each time (dispatch on your own branch reset to that commit, or on the owner's Mac at night), then fix it in its own small PR.
- **High-risk PRs run the whole UI suite themselves** and never wait for a batch: stored data and its migrations (any file declaring a SwiftData `@Model`, `Models.swift`, `Schema*.swift`, `AppIdentityMigration.swift`), sharing and the sync format (`Sharing/`, `MomentsCore` `Sync/`, the CloudKit schema), backups and the stores they carry, the app's identity and signing (`Signing.xcconfig`, `Moments-Info.plist`, entitlements, `scripts/release_mac.sh`), and a version bump. `ui-tests.yml` picks the whole suite for these on its own; keep its trigger paths covering them.
- A PR that changes the UI tests, the core list or `ui-tests.yml` also runs the whole suite, except when the only test files it changes are the page probe or the release tour: neither runs in the suite (the PR still builds them).
- For a quick UI probe, dispatch `ui-tests.yml` by hand with `only_testing` (for example `MomentsUITests/MomentsUITests/testDoubleClickRenamesATripInPlace`). Manual runs are never cancelled.
- The log API returns only about the last 5,000 lines: look for the `FAILURES-BEGIN`/`FAILURES-END` block, and rerun a single test with `only_testing`. Artifact zips may fail to download.
- Logic that needs no AppKit, SwiftUI, SwiftData, CoreGraphics or ImageIO belongs in the `MomentsCore` package (`macos/MomentsCore`) with its tests there, so Linux checks it in minutes. Guard any Apple-only API in the package with `#if canImport(...)`.
- Cache every download or build that CI repeats (tools, packages, build products, test fixtures), keyed by runner OS plus the hash of the lock file or tool version, with restore keys. Never cache signing or release outputs. A new cache is accepted after two runs where the second hits the cache, with both times in the PR.
- **The owner's Mac as a runner.** maple's Mac runs this repository's Mac jobs (account `macci`, no sudo or Homebrew), shared with Lantern and XL_Translator. Its rules live on the Mac in a guard that Lantern's runner thread maintains; never change anything under `/usr/local/libexec/maple-mac-ci/` or `/tmp/maple-mac-ci.d`, never install another runner, and send rule changes to Lantern's thread. Two lanes, chosen by label: `moments-photo-memory-mac-build` (parallel lane: builds, unit tests, checks that open no window; up to 2 jobs on the Mac) for `macos.yml`'s `native` (the unit-test host stays invisible, and the iPhone simulator runs headless), and `moments-photo-memory-mac-window` (window lane: real windows, UI tests; 1 at a time, beside 1 parallel job; the old label `moments-photo-memory-mac` is the same lane) for the UI suite and a page probe run by hand on the Mac. The guard drops to one job when maple is using the Mac or it runs hot, and takes turns between repositories. Keep window jobs under about 30 minutes where possible: another repository's window job waits for them. It sets `MAPLE_MAC_CORES` (half the cores) for each job; every `xcodebuild` passes `-jobs "$MAPLE_MAC_CORES"` and `swift test` passes `--jobs` when it is set (two full-speed builds once overheated the Mac into sleep). Mac jobs go there while it is reachable and to GitHub's Macs while it is not (maple, 12-05): a small ubuntu job (`scripts/mac_pick.py pick`) reads `mac-heartbeat.yml`, a few-second job on the parallel lane every 15 minutes that downloads 256 KB from the host every "Set up job" uses; the Mac counts as unreachable when no heartbeat passed in 40 minutes, one has waited 20 minutes, or the download was too slow, unless one of this repository's jobs is running there. `mac-rescue.yml` moves a run whose Mac job has waited 20 minutes while the Mac is unreachable (cancel, then re-run all jobs, so the pick runs again; at most twice per run). GitHub's Macs also for a fork's pull request (enforced in the end by the guard on the Mac, since a fork can edit workflows), a manual run with `runner: hosted` (or a GitHub image), or when maple sets `MAC_RUNNER` (App checks) or `MAC_UI_RUNNER` (UI suite) to `hosted`; threads cannot change those variables. The page probe stays on GitHub's Macs unless a manual run asks for `self`, because earlier probe results were measured there. UI tests run there since Lantern's install command granted `macci` UI automation (12-04; a single test passed). Nothing captured on that Mac goes into the public logs or artifacts: evidence screenshots, the flash images and the UI screenshot upload run only on GitHub's Macs, and a page probe there drops its screen capture and process list before upload (a capture there shows `macci`'s desktop); rerun on GitHub's Macs (`runner: hosted`) when a screenshot is needed. On that Mac the build folders live in `~/ci/moments-photo-memory` outside the checkout, and the Actions build caches are skipped. It runs a newer macOS and Xcode than GitHub's Macs, so a test that fails only there may be environmental: rerun it with `runner: hosted` before blaming the change. `timeout-minutes` includes the wait in the Mac's queue, so keep it at 60 or more. Heavy work by hand on that Mac goes through `mac-ci-turn <command>` (`--alone` for the whole Mac). Signing and release builds never run there through CI.
- Hosted Macs are scarce: no extra macOS jobs or workflows without a reason; prefer adding steps to `macos.yml`. A temporary switch to another runner image to reproduce a problem is fine; switch back afterwards.
- CI builds without signing. Signing and packaging happen locally on the Mac with `scripts/release_mac.sh` (Developer ID, optional notarization, arm64 only; `--dry-run` prints the plan). Entitlements and the hardened runtime are off in committed builds, because CI signs UI-test builds ad hoc and macOS kills an ad-hoc app that claims iCloud; the script and `Local.xcconfig` turn them on. Developer credentials stay in the Mac's keychain and the gitignored `Local.xcconfig`.
- The bundle identifier `com.momentsphotomemory.Moments` and the iCloud container `iCloud.com.momentsphotomemory.Moments` are registered with Apple and final; never rename them. Code reads the container from the Info.plist key `MomentsCloudKitContainerIdentifier`.
- The container's Production CloudKit schema is `macos/Config/CloudKitSchema.ckdb`, generated from `SyncSchema.swift` by `scripts/cloudkit_schema.py` and checked in CI. Production only grows: a type or field can be added, never removed or retyped. A change to `SyncSchema.swift` regenerates the file, imports it into Development (CloudKit Console › Import Schema) and is deployed to Production with the owner's go-ahead before any build that writes it ships.

## Verification before handing over

Every check runs in the cheapest, fastest place that can prove it, and moves to a later tier only when the earlier one truly cannot. Cloud threads cannot reach the owner's Mac themselves; work for it goes through the coordinator to the Mac sessions (see Threads and work split).

1. **The thread's own cloud container (default, no queue):** the `MomentsCore` package tests (`swift test`), the web prototype and Node checks, the privacy and repository checks, scripts and their tests. New logic goes into `MomentsCore` so that it is checked here.
2. **GitHub hosted Mac (on demand):** whatever needs AppKit, SwiftUI, SwiftData, Vision, MapKit or PhotoKit: the app build, `MomentsTests`, the UI suite on synthetic data, the Release build and its architecture check, translations. The app ships for Apple silicon Macs on macOS 15 and later: every check runs on the newest macOS (`macos-latest`, or the owner's Mac), and main's daily check runs the core UI tests on GitHub's macOS 15 image (and, once every unit test passes there, `MomentsTests` and the `MomentsCore` tests), built with the newest Xcode that image has and without the app icon or its tests, as that Xcode cannot compile the icon on macOS 15 (`.github/actions/newest-xcode`; see CI). To reproduce something on macOS 15, dispatch `macos.yml` or `ui-tests.yml` with `runner: macos-15`.
3. **Sessions on the owner's Mac (through the coordinator, see Threads and work split):** what needs a real Mac of the owner's kind but not the owner in person: page-probe and timing runs (at night, when it is the checking machine), the large map, UI or unit tests when the hosted Macs are stuck in a queue, and two-person sharing as a run of the sharing lab (`docs/sharing-lab.md`): one script runs the whole flow between two macOS users set aside for it, on CloudKit's development environment with synthetic photos, and writes a report. Hand one over for any change to sharing or sync. Nothing there opens a window while the owner is using the Mac.
4. **The owner's handover list (only what no runner can do):** the real Photos library and real user data, signing and notarization with `scripts/release_mac.sh`, the final check of sharing with both real accounts and the release build (the only part of sharing that needs the two people), upgrading a copy of the real store before a release, and problems seen only on the owner's newer macOS. Before an item goes on the list, try a substitute (synthetic data, a runner, a simulated service); it goes on the list only when none can prove it.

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
- Original photos are downloaded from iCloud only when the owner opens a large view or plays a video. One exception (owner, 2026-12-05): while packing a chapter film, a clear copy that is not on the Mac may be fetched from iCloud once at 2048 px, never the original. Face scanning, burst detection and every other background job use only images already on the device. Missing a very small face is an accepted cost.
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
- **What the app sends to an AI or any other third party** is the owner's decision, one flow at a time (the people's own iCloud and the partner are not third parties here). Originals, videos, file names, paths, EXIF and exact coordinates never go out. Face data (people's names, who is in which photo, face positions, embeddings, face crops) never goes to an AI or any third party, except for chapter films below. Memory organizing sends only the user's own words, the photo's date and its place name to the AI the user set up.
- **Chapter films (owner, 2026-12-05):** to make one chapter's animated film, the app may send that chapter's package to Claude only, through the owner's own relay: both people's memories, comments and place notes; the chapter's days, places and route as the app already grouped them (coordinates rounded to about 1 km, private places such as home and work left out); who is in each photo; a thumbnail of at most 512 px on the long edge for every photo; and clear copies of at most 2048 px on the long edge for up to about 60 photos most likely to appear, plus any single photo Claude asks for while drawing. Never originals, videos, file names, paths, other EXIF, face embeddings or face crops. The relay deletes a package once its film is collected, and nothing from a package, a character design or a finished film is committed to any repository.

## UI

- Follow `docs/ui-quality-principles.md`, adapted to native macOS conventions. New screens and sheets use the shared Paper design layer in `macos/Sources/Moments/Design/Paper.swift` (tones, text field style, sheets, form labels, motion).
- The interface is locked to light appearance. Check every UI change at a small window (about 900×600) as well as a large one. When space is tight show icons only, otherwise icon and label.
- Every user-visible string needs German and Chinese (Simplified) as well as English. Add them with `scripts/add_translations.py`; the translation check in `macos.yml` fails on any string missing de or zh-Hans.
- **Big UI changes need a mock-up before implementation.** Make a single-file static HTML sample (synthetic data only, no build step) that shows the states that matter: empty, loading, normal or expanded, and any dangerous confirmation. Show it to the owner and implement after they agree. Big means any of: a new screen, sheet or panel; a changed layout or navigation structure; a new interaction pattern (gesture, drag, multi-step flow); or a change to how a whole page looks. Small means no mock-up: bug fixes, spacing or alignment, wording of existing strings (still the owner's call, see Who decides), icon swaps, moving one control within the same container, and adding a state to an existing view in the existing style. When unsure, treat it as small if the owner can judge it from one screenshot after the fact, otherwise as big.
- Respect reduced motion. Never lose user input, memories, tags or filter state on view switches.
- A new page, sheet, alert, confirmation, popover, menu or empty state gets a stop in the release tour (`macos/Tests/MomentsUITests/MomentsVisualTourUITests.swift`: open it, `shot` it with its Chinese name, close it), so the overview the owner sees before a release shows it.

## Docs and design checks

- `guard.yml` runs `scripts/check_docs.py` on every PR and on `main`, in about a second. It fails when a current document (this file and `docs/`) names a path, file or test that does not exist; when the CI table above or a checked table in `docs/architecture.md` (directories, checks) no longer matches the repository; when the tempo or number tables in `docs/design/motion.md` no longer match the code (`MotionTempo.swift`, `Motion` in `Paper.swift`, `MotionTiming`, `RemovalMotion`, `ViewerZoomPath`, the paper plane); or when a PR changes code that a document describes without changing that document (workflows: this file's CI section; the sharing lab: `docs/sharing-lab.md`; the tempos in `MotionTempo.swift`: `docs/design/motion.md`). If the document truly needs no change, add a line `Docs-not-needed: <reason>` to the PR description or to a commit message; editing the description runs the check again.
- Update `docs/architecture.md` in the same PR that adds or removes a directory of Swift sources, a top-level folder or a `scripts/check_*` check, or moves one of the shared paths it lists.
- `guard.yml` also runs `scripts/check_design.py`, in about a second, on the Swift sources and String Catalogs. In app code outside `Design/` it stops a hard-coded colour or system colour, a hard-coded font size, an animation with its own duration or curve (use `Motion`), a bare `ProgressView` spinner (use `WaitingIndicator`), a rounded-border text field (use `.paper`), a `*Sheet` view in a file that never uses `PaperSheet`, an `NSAlert`, and a shadow not in `Paper.shadow`. In app code it also stops `try? context.save()` (use `saveOrReport()`), image decoding outside the shared decoders, and an `@Query` of photos or faces (use `LibraryStore` or `PhotoReplica`); in app and package code, logging around `MomentsLog`; an import of UI or Apple-only frameworks that the Linux build of `MomentsCore` would reach, and an `import AppKit` that the iPhone build of a file listed in `macos/ios-shared-sources.txt` would reach (both read the `#if` branches). In the catalogs it stops an entry without German or Chinese; a word or mark that the glossary in `docs/design/copy.md` rules out (章节 for Chapters, straight quotes, three dots for an ellipsis…), read from that table so the guide and the check always agree; and, in Chinese, half-width punctuation or no space between Chinese and Latin letters or digits. The glossary only grows: a term comes out only through a PR (never a direct push to `main`), with a commit message line `Glossary-removed: <when the owner changed it>`. A catalog entry the owner approved as it is goes in the guide's exceptions table, with the rule it skips and why.
- Code that broke a rule before the check existed is listed per rule and file in `scripts/design_baseline.json`. The list only shrinks: a file with more cases than listed fails, and so does a file the PR changed that now has fewer, until `python3 scripts/check_design.py --update` lowers the list in the same PR (it refuses to raise a rule's total, so moving code between files is fine). A line that truly needs an exception says why at its end, or on a line of its own just above it: `// design-allow: <rule> <reason>`. On a PR the list is also held to `main`'s, so raising a number by hand fails; a renamed file keeps its count after `--update`, but old code moved into another file counts as new. `--list <rule>` prints a rule's listed cases for anyone clearing them.
- `guard.yml` also runs `scripts/check_tour.py`: a PR whose app files gain a `.sheet`, `.alert`, `.confirmationDialog`, `.popover`, `.contextMenu`, `Menu`, `.fileImporter`/`.fileExporter`, `.inspector`, `ContentUnavailableView` or a new `struct …Screen`/`…Page` view (comments do not count) fails unless it also changes the release tour (see UI). When no new stop is needed, a line `Tour-not-needed: <reason>` in the PR description or a commit message lets it through.
- Each message says what to change. Fix the document or the code; never loosen a check or widen its exceptions to get green.
- Finished or superseded plans, audits and acceptance records move to `docs/archive/` (in the project folder: `archive/`, keeping the original path), with a first line saying they are history and not a reason to change code, and a row in `docs/archive/README.md`. Move, never delete, and never change the original text.
- A docs-only edit pushed straight to `main` (see Merging) runs `python3 scripts/check_docs.py` first as well, so `main` never turns red on a stale path, and `python3 scripts/check_design.py` too when it touches `docs/design/copy.md`, whose tables are that check's rules.

## Before marking a PR ready

```sh
swift test --package-path macos/MomentsCore   # if you have a Swift toolchain
python3 -m unittest discover -s tests          # builds dist/ first
for f in tests/check-*.mjs; do node "$f" || exit 1; done
python3 scripts/check_privacy.py
python3 scripts/check_docs.py --base origin/main
python3 scripts/check_design.py --base origin/main
git diff --check
```
On a Mac, also `python3 tests/check-apple-host.py` and `python3 tests/check-apple-bridge.py`. Swift app code is verified by `macos.yml` and `ui-tests.yml`; a Linux sandbox cannot build it. The app build command used by CI is `xcodegen generate --spec macos/project.yml` followed by `xcodebuild -project macos/Moments.xcodeproj -scheme Moments -destination 'platform=macOS' -derivedDataPath macos/.derivedData CODE_SIGNING_ALLOWED=NO build test`.

## Releases

- Tagging and publishing need the repository owner's explicit go-ahead for each step.
- No release build while any item on the owner's handover list is pending (see Verification).
- **Before every release, `python3 scripts/preflight.py`** on the pushed commit to release (a cloud thread runs it in the background; it waits for GitHub). It runs every Linux check here, reads or starts the Mac build, unit tests and whole UI suite for that exact commit, and starts the release tour (`ui-tests.yml`, suite `tour`, always on a GitHub Mac with synthetic data), whose overview images it reads back from the job log. It writes `report.md` and `overview-zh-Hans.jpg` / `overview-en.jpg` (default folder `qa/preflight/<date>-<commit>`, gitignored; a thread passes `--out` into the project's shared files so the owner can open them). Send the owner both images with the report; release only when the report is green and the owner has looked them over. A shot the tour could not reach shows as a red card and fails the tour: fix the tour or the app, never drop the stop.
- Version: bug-fix releases bump the third number, features the second, a change in what the app fundamentally is the first.
- Release notes are written for the app's two users in plain language, Chinese first, each item one or two sentences saying what it was like before and what it is like now. No implementation details; leave out problems introduced and fixed within the same cycle; merge pure UI polish into one line. State signing and notarization from the actual build, never copied from the previous release.

## Working with the owner

- Reply in concise Chinese, lead with the outcome, and say what is done, in progress, and waiting on the owner. Keep long material in a file.
- Preserve originals and unrelated work; start file organization read-only.
- Release tags, publishing, and any external write need explicit owner approval.
