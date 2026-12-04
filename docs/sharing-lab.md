# Sharing lab

The sharing lab runs Moments' whole two-person sharing flow with nobody at
either side: two macOS users on the owner's Mac are set aside for it, each
signed in to the Apple Account that plays one side and left logged in in the
background, and a script drives a development-signed debug build of Moments
in both. It replaces "send her the build, ask her to try it, relay what went
wrong" for everything except one final check with the real accounts.

## What runs where

| Part | Where | What |
|---|---|---|
| `SharingLabMailbox` (`macos/MomentsCore/Sources/MomentsCore/SharingLab/`) | the app, tested on Linux | the folder the script and the app talk through: `inbox/<n>.json` commands, `outbox/<n>.json` answers (named after the command's file), `hello.json` once the app listens |
| `SharingLabRemote` (`macos/Sources/Moments/Sharing/SharingLab.swift`, debug builds only) | the app in each test user | carries the commands out through the real `SharingController`, store and sync engine |
| `scripts/sharing_lab_helper.sh` | each test user, as a login agent | on request, starts Moments from the lab's build with an empty library, quits it, or saves its log |
| `scripts/sharing_lab.py` | the owner's own user | builds the app, has both helpers start it, runs the scenario, writes the report |
| `/Users/Shared/MomentsLab` | shared | the build, the helper, and one folder per side (mailbox, helper requests, log); each side's folder is writable only by its test user |

The app's lab commands: `ping`, `seed` (synthetic trips with real JPEG files),
`invite` (adds the partner to the share by the email address or phone number
of their Apple Account, as the sharing panel does), `accept` (opens the link
in code: CloudKit supports this "in-process" acceptance), `shareTrip`,
`unshareTrip`, `writeMemory`, `renameTrip`, `sync` (what the Sharing page's
Sync now button does, nothing more), `snapshot`, `leave`, `stopSharing`,
`wipeCloud`.

The scenario: both signed in on the development environment → leftovers
removed → synthetic trips on both sides → invite → accept in code → the owner
sees the partner joined → the shared trip arrives with its previews → her
memory reaches him and his reaches her → rename → a second trip shared, then
unshared → unshared and her own trips never cross → she leaves and her words
stay with him → he stops sharing. Each step syncs both sides while it waits
and records how long the other side took. The apps are never relaunched
during a run, so anything a person would only see after reopening the app
fails its step.

## Safety

- The lab exists only in debug builds and only with `-MomentsSharingLab
  <folder>`. It starts only in a macOS user that the helper's installer
  marked as set aside for the lab (or in a virtual Mac), and never in a build
  signed for CloudKit's production environment; otherwise the app writes why
  into `hello.json` and the run stops there. A debug build shares the release
  build's library folder, so the owner's own user, where the real library
  lives, never runs it. The installer refuses to run in the user that runs
  the lab.
- Every step that reaches iCloud is refused unless the build is signed for
  CloudKit's **development** environment, so the lab never touches the
  production data the real app uses.
- Photos are synthetic gradients with coordinates near 0,0. Nothing from the
  owner's library goes into the test users. In each test user, the account's
  iCloud Photos, iCloud Drive, Passwords and Find My are turned off: only app
  data (CloudKit) is used.
- The user that runs the CI runner is not one of the test users: UI tests
  start and quit Moments in that user, which would collide with the lab's.
- The partner account's sign-in name is only in the local config file
  (`~/Moments-Builds.noindex/sharing-lab/config.json`), never in the
  repository. Every file a run writes (report, transcript, app logs, the copy
  in `results_copy`) and what it prints show it as `<redacted>`. App logs are
  read by the lab app's process id, so no other copy of Moments is read.
- Each run starts from an empty library in each test user and wipes the
  development zone and share at the end. Whatever goes wrong, a report is
  written and both apps are quit.

## One-time setup (on the owner's Mac)

1. In the owner's own user: `python3 scripts/sharing_lab.py init`, then fill
   in the config's `partner.account` (the email address or phone number the
   partner side's Apple Account signs in with, which the owner side invites)
   and `team`. Then `python3 scripts/sharing_lab.py setup`, which makes the
   shared folder and prints one install line per test user. Both can run
   before the test users exist.
2. Two standard (not administrator) macOS users for the lab, with the short
   names the config expects: `momentsowner` and `momentspartner` (or change
   `owner.user` and `partner.user`).
3. **The account's owner, once in each test user** (the only step that needs
   a person): sign in to that side's Apple Account; in iCloud settings turn
   off Photos, iCloud Drive, Passwords and Find My; open Terminal and paste
   the install line (`bash /Users/Shared/MomentsLab/helper.sh install owner`
   or `... partner`); switch back to the owner's own user without logging
   out.
4. `python3 scripts/sharing_lab.py status` lets both users into their
   folders and says whether both are ready.

The build is signed for development with the owner's developer team;
`-allowProvisioningUpdates` registers this Mac if it is not yet. The first
build may ask for keychain access to the signing key: choose Always Allow
once. After the Mac restarts, both test users have to be logged in again
(log in, then switch back); until then a run stops at its first line saying
which user is not logged in.

## Each run

```sh
python3 scripts/sharing_lab.py run            # build, start both apps, run, quit
python3 scripts/sharing_lab.py run --no-build # reuse the last build
python3 scripts/sharing_lab.py scenario       # apps already listening
python3 scripts/sharing_lab.py stop           # quit Moments in both test users
```

Results go to `~/Moments-Builds.noindex/sharing-lab/results/<run>/`:
`summary.md` (one line per step, with seconds; the first line is getting both
users and apps ready), `report.json`, `transcript.json` (every command and
answer), and each app's log. Nothing opens in the owner's own user, so a run
never takes over the screen; it still builds and runs two copies of Moments,
so it runs when the owner is not using the Mac. `build`, `run` and `scenario`
keep the Mac awake while they last (`caffeinate`); a MacBook still has to be
on power with its lid open.

If a run stops at the first line because an app never started listening, a
prompt may be waiting in that test user: switch to it once and look.

## What the lab does not prove

These stay on the owner's final check with the real accounts:

- the release build (Developer ID) and CloudKit's production environment;
- the system sharing panel and clicking the link in Messages or Mail (the lab
  adds the participant and accepts in code, the documented in-process path);
- how quickly a change arrives through push alone (the lab syncs as Sync now
  does);
- the real accounts' regions and settings, and two separate Macs.

Regions: Apple does not document whether CloudKit sharing works between every
pair of iCloud regions (iCloud in China mainland is operated separately). If
the lab's two accounts are in two different regions and a step fails only
there, try two accounts in one region before reading it as a bug in Moments.

## Later: iPhone

When the iPhone app exists, an iPhone (or simulator) signed in to the owner
side's account joins the same scenario as "his phone", through the same
mailbox.
