# Sharing lab

The sharing lab runs Moments' whole two-person sharing flow with nobody at
either Mac: two macOS virtual machines on the owner's Mac, each signed in to
one Apple Account used for testing, both running a development-signed debug
build of Moments that a script drives. It replaces "send her the build, ask
her to try it, relay what went wrong" for everything except one final check
with the real accounts.

## What runs where

| Part | Where | What |
|---|---|---|
| `SharingLabMailbox` (`macos/MomentsCore/Sources/MomentsCore/SharingLab/`) | the app, tested on Linux | the folder the script and the app talk through: `inbox/<n>.json` commands, `outbox/<n>.json` answers (named after the command's file), `hello.json` once the app listens |
| `SharingLabRemote` (`macos/Sources/Moments/Sharing/SharingLab.swift`, debug builds only) | the app in each virtual Mac | carries the commands out through the real `SharingController`, store and sync engine |
| `scripts/sharing_lab.py` | the owner's Mac | builds the app, starts the machines without a window, deploys, runs the scenario, writes the report |
| virtual Macs (tart, Apple's Virtualization framework) | the owner's Mac | one per account; macOS 15 or later, so iCloud works inside them |

The app's lab commands: `ping`, `seed` (synthetic trips with real JPEG files),
`invite` (adds the partner to the share by the email address or phone number
of their Apple Account, as the sharing panel does), `accept` (opens the link
in code: CloudKit supports this "in-process" acceptance), `shareTrip`,
`unshareTrip`, `writeMemory`, `renameTrip`, `sync` (what the Sharing page's
Sync now button does, nothing more), `snapshot`, `leave`, `stopSharing`,
`wipeCloud`.

The scenario: both signed in on the development environment → leftovers
removed → synthetic trips on both Macs → invite → accept in code → the owner
sees the partner joined → the shared trip arrives with its previews → her
memory reaches him and his reaches her → rename → a second trip shared, then
unshared → unshared and her own trips never cross → she leaves and her words
stay with him → he stops sharing. Each step syncs both Macs while it waits and
records how long the other side took. The apps are never relaunched during a
run, so anything a person would only see after reopening the app fails its
step.

## Safety

- The lab exists only in debug builds and only with `-MomentsSharingLab
  <folder>`. It starts only inside a virtual Mac and never in a build signed
  for CloudKit's production environment; otherwise the app writes why into
  `hello.json` and the run stops there. A debug build shares the release
  build's library folder, so this keeps the lab's synthetic trips out of a
  real library.
- Every step that reaches iCloud is refused unless the build is signed for
  CloudKit's **development** environment, so the lab never touches the
  production data the real app uses.
- Photos are synthetic gradients with coordinates near 0,0. Nothing from the
  owner's library goes into the machines. In each machine, the account's
  iCloud Photos, iCloud Drive, Passwords and Find My are turned off: only app
  data (CloudKit) is used.
- The partner account's sign-in name is only in the local config file
  (`~/Moments-Builds.noindex/sharing-lab/config.json`), never in the
  repository. Every file a run writes (report, transcript, app logs, the copy
  in `results_copy`) and what it prints show it as `<redacted>`.
- The script uses a key of its own for the machines (in the lab folder); the
  owner's SSH keys are not used.
- Each run starts from an empty library in each machine and wipes the
  development zone and share at the end. Whatever goes wrong, a report is
  written and the machines are stopped.

## One-time setup (on the owner's Mac)

1. `brew install cirruslabs/cli/tart` and `brew install xcodegen` if missing.
2. `python3 scripts/sharing_lab.py init`, then fill in `partner.account` in
   the config: the email address or phone number the partner side's Apple
   Account signs in with, which the owner side invites (and `results_copy` if
   a report copy should land somewhere else too).
3. `python3 scripts/sharing_lab.py create` clones the two machines from a
   vanilla macOS image.
4. `python3 scripts/sharing_lab.py signin owner`, then `signin partner`: each
   opens one machine in a window. **The account's owner signs in** (password and
   verification code); this is the only step that needs a person. Then, in the
   machine's iCloud settings, turn off Photos, iCloud Drive, Passwords and
   Find My.
5. `python3 scripts/sharing_lab.py udid` prints each machine's provisioning
   UDID. Register both as Mac devices in the developer account (Certificates,
   Identifiers & Profiles › Devices), so the development provisioning profile
   covers them; `-allowProvisioningUpdates` then picks them up.

## Each run

```sh
python3 scripts/sharing_lab.py run            # build, start, deploy, run, stop
python3 scripts/sharing_lab.py run --no-build # reuse the last build
python3 scripts/sharing_lab.py run --window   # the same, with the machines in windows
python3 scripts/sharing_lab.py scenario       # apps already listening
```

Results go to `~/Moments-Builds.noindex/sharing-lab/results/<run>/`:
`summary.md` (one line per step, with seconds; the first line is getting the
machines and apps ready), `report.json`, `transcript.json` (every command and
answer), and each app's log. The machines run without a window, so a run
never takes over the screen; it still builds and uses memory (two machines of
6 GB), so it runs when the owner is not using the Mac.

If a run stops at the first line because an app never started listening, a
permission prompt may be waiting inside a machine (for example access to the
shared folder): run once with `--window` while someone is at the Mac and
allow it. The first build may ask for keychain access to the signing key;
choose Always Allow once.

## What the lab does not prove

These stay on the owner's final check with the real accounts:

- the release build (Developer ID) and CloudKit's production environment;
- the system sharing panel and clicking the link in Messages or Mail (the lab
  adds the participant and accepts in code, the documented in-process path);
- how quickly a change arrives through push alone (the lab syncs as Sync now
  does);
- the real accounts' regions and settings.

Regions: Apple does not document whether CloudKit sharing works between every
pair of iCloud regions (iCloud in China mainland is operated separately). If
the lab's two accounts are in two different regions and a step fails only
there, try two accounts in one region before reading it as a bug in Moments.

## Later: iPhone

When the iPhone app exists, an iPhone simulator signed in to the owner side's
account joins the same scenario as "his phone", through the same mailbox.
