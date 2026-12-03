#!/usr/bin/env python3
"""Sharing lab: Moments' whole two-person sharing flow, run by a script.

Two macOS virtual machines on the owner's Mac each sign in to one Apple
Account used for testing. Both run a development-signed debug build of Moments started with
`-MomentsSharingLab <folder>`, which takes commands through that folder
(see macos/Sources/Moments/Sharing/SharingLab.swift). This script builds the
app, starts the machines without a window, runs the scenario (invite, accept,
share a trip, write memories, rename, unshare, leave, stop) and writes a
report. See docs/sharing-lab.md for the one-time setup.

Everything stays on the Mac: synthetic photos, CloudKit's development
environment, results in a local folder. The partner account's sign-in name
lives only in the local config file, never in the repository, and is
replaced by <redacted> in every file the lab writes.

Only the Python standard library is used, so the scenario logic is tested on
Linux (tests/test_sharing_lab.py) with fake apps behind the same mailbox.
"""
from __future__ import annotations

import argparse
import datetime as _dt
import json
import os
import re
import shlex
import shutil
import socket
import subprocess
import sys
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable

REPO = Path(__file__).resolve().parents[1]
DEFAULT_ROOT = Path("~/Moments-Builds.noindex/sharing-lab").expanduser()
GUEST_LAB = "/Volumes/My Shared Files/lab"
BUNDLE_ID = "com.momentsphotomemory.Moments"

CONFIG_TEMPLATE = {
    "owner": {"vm": "moments-lab-owner"},
    "partner": {"vm": "moments-lab-partner", "account": "APPLE-ACCOUNT-OF-THE-PARTNER"},
    # A vanilla macOS image (Setup Assistant done, Remote Login on, user
    # admin/admin, automatic login). iCloud needs macOS 15 or later.
    "image": "ghcr.io/cirruslabs/macos-tahoe-vanilla:latest",
    "vm_user": "admin",
    "cpu": 4,
    "memory_mb": 6144,
    # Optional: a folder the report is also copied to (for example one a
    # Claude thread can read).
    "results_copy": "",
}


# MARK: Mailbox and devices


class LabError(Exception):
    """A step that cannot go on: the app said no, or nothing came in time."""


class Device:
    """One Moments app, reached through its mailbox folder."""

    def __init__(self, name: str, folder: Path, *, answer_timeout: float = 180.0, poll: float = 0.25,
                 clock: Callable[[], float] = time.monotonic, sleep: Callable[[float], None] = time.sleep):
        self.name = name
        self.folder = Path(folder)
        self.answer_timeout = answer_timeout
        self.poll = poll
        self.clock = clock
        self.sleep = sleep
        self.sequence = 0
        self.transcript: list[dict] = []

    @property
    def inbox(self) -> Path:
        return self.folder / "inbox"

    @property
    def outbox(self) -> Path:
        return self.folder / "outbox"

    @property
    def hello_file(self) -> Path:
        return self.folder / "hello.json"

    def clear(self) -> None:
        """Empties the inbox and outbox; an app already listening goes on."""
        for sub in (self.inbox, self.outbox):
            if sub.exists():
                shutil.rmtree(sub)
            sub.mkdir(parents=True)
        self.sequence = 0

    def reset(self) -> None:
        """Empties the whole mailbox before the app starts."""
        self.clear()
        if self.hello_file.exists():
            self.hello_file.unlink()

    def read_hello(self) -> dict | None:
        """The app's hello, if it has said one. An app that will not run
        the lab (not in a virtual Mac, or a production build) says why."""
        if not self.hello_file.exists():
            return None
        try:
            hello = json.loads(self.hello_file.read_text())
        except json.JSONDecodeError:
            return None
        if hello.get("refused"):
            raise LabError(f"{self.name}: the app will not run the lab: {hello['refused']}")
        return hello

    def wait_hello(self, timeout: float) -> dict:
        deadline = self.clock() + timeout
        while self.clock() < deadline:
            hello = self.read_hello()
            if hello is not None:
                return hello
            self.sleep(self.poll)
        raise LabError(f"{self.name}: the app did not start listening within {timeout:.0f} s. If this keeps "
                       "happening, a permission prompt may be waiting inside the machine: run again with "
                       "--window to see it.")

    def send(self, op: str, **args: str) -> dict:
        """Sends one command and waits for its answer. A refused command
        raises with the app's own words."""
        self.sequence += 1
        ident = f"{self.sequence:04d}"
        self.inbox.mkdir(parents=True, exist_ok=True)
        payload = {"id": ident, "op": op, "args": {k: str(v) for k, v in args.items()}}
        temp = self.inbox / f".{ident}.json.tmp"
        temp.write_text(json.dumps(payload))
        temp.rename(self.inbox / f"{ident}.json")
        answer_path = self.outbox / f"{ident}.json"
        deadline = self.clock() + self.answer_timeout
        while self.clock() < deadline:
            if answer_path.exists():
                try:
                    answer = json.loads(answer_path.read_text())
                except json.JSONDecodeError:
                    self.sleep(self.poll)
                    continue
                self.transcript.append({"op": op, "args": _redact(args), "ok": answer.get("ok"),
                                        "error": answer.get("error"), "seconds": answer.get("seconds")})
                if not answer.get("ok"):
                    raise LabError(f"{self.name} {op}: {answer.get('error')}")
                return answer.get("result", {})
            self.sleep(self.poll)
        self.transcript.append({"op": op, "args": _redact(args), "ok": None, "error": "no answer"})
        raise LabError(f"{self.name} {op}: no answer within {self.answer_timeout:.0f} s")


def _redact(args: dict) -> dict:
    """The partner's account name stays out of reports."""
    return {k: ("<redacted>" if k == "account" else v) for k, v in args.items()}


class Redactor:
    """Takes a sign-in name (email address or phone number) out of text:
    as written, in any letter case, and a phone number's digits with any
    spacing (the full number, and its last ten digits without the country
    code). Apple's error messages and the app's log may quote it."""

    def __init__(self, *secrets: str):
        patterns: set[str] = set()
        for secret in secrets:
            value = (secret or "").strip()
            if len(value) < 3:
                continue
            patterns.add(re.escape(value))
            digits = "".join(ch for ch in value if ch.isdigit())
            if "@" not in value and len(digits) >= 6:
                for run_ in {digits, digits[-10:]}:
                    patterns.add(r"[\s\-().+]*".join(run_))
        ordered = sorted(patterns, key=len, reverse=True)
        self.pattern = re.compile("|".join(ordered), re.IGNORECASE) if ordered else None

    def text(self, value: str) -> str:
        return self.pattern.sub("<redacted>", value) if self.pattern else value

    def folder(self, folder: Path) -> None:
        """Rewrites every file under `folder` without the name."""
        for path in sorted(folder.rglob("*")):
            if path.is_file():
                text = path.read_bytes().decode("utf-8", errors="replace")
                cleaned = self.text(text)
                if cleaned != text:
                    path.write_text(cleaned)


# MARK: Reading a snapshot


def trip(snapshot: dict, trip_id: str) -> dict | None:
    for value in snapshot.get("trips", []):
        if value.get("id") == trip_id:
            return value
    return None


def memories(snapshot: dict, *, text: str | None = None) -> list[dict]:
    found = snapshot.get("memories", [])
    return [m for m in found if text is None or m.get("text") == text]


# MARK: Scenario


@dataclass
class Step:
    name: str
    title: str
    status: str = "pending"  # passed, failed, skipped
    seconds: float = 0.0
    detail: str = ""


@dataclass
class Report:
    run_id: str
    started: str
    steps: list[Step] = field(default_factory=list)
    notes: list[str] = field(default_factory=list)

    @property
    def passed(self) -> bool:
        return all(s.status == "passed" for s in self.steps) and bool(self.steps)

    def to_json(self) -> dict:
        return {
            "run_id": self.run_id,
            "started": self.started,
            "passed": self.passed,
            "steps": [s.__dict__ for s in self.steps],
            "notes": self.notes,
        }

    def to_markdown(self) -> str:
        mark = {"passed": "✅", "failed": "❌", "skipped": "⏭️", "pending": "…"}
        lines = [
            f"# Sharing lab {self.run_id}",
            "",
            f"Result / 结果: {'PASSED 通过' if self.passed else 'FAILED 未通过'}",
            "",
            "| | Step / 步骤 | Seconds | Detail |",
            "|---|---|---:|---|",
        ]
        for s in self.steps:
            detail = s.detail.replace("|", "\\|").replace("\n", " ")
            lines.append(f"| {mark.get(s.status, '?')} | {s.title} | {s.seconds:.1f} | {detail} |")
        if self.notes:
            lines += ["", "## Notes", ""] + [f"- {n}" for n in self.notes]
        return "\n".join(lines) + "\n"


OWNER_TRIPS = [
    {"id": "lab-trip-1", "name": "Lab Trip 1", "photos": 3},
    {"id": "lab-trip-2", "name": "Lab Trip 2", "photos": 2},
    {"id": "lab-private", "name": "Lab Private", "photos": 2},
]
# Index 11: another week, place and colours than the owner's trips (the
# app's hue for photo p of trip index i is (5 i + p) mod 12), so her own
# photos are no copies of his.
PARTNER_TRIPS = [{"id": "lab-partner-own", "name": "Lab Partner Own", "photos": 2, "index": 11}]


class Scenario:
    """The whole flow. Each step waits for the other Mac to show the result,
    syncing both sides while it waits, and records how long that took."""

    def __init__(self, owner: Device, partner: Device, partner_account: str, *, run_id: str | None = None,
                 wait_timeout: float = 300.0, poll: float = 3.0,
                 clock: Callable[[], float] = time.monotonic, sleep: Callable[[float], None] = time.sleep):
        self.owner = owner
        self.partner = partner
        self.partner_account = partner_account
        self.run_id = run_id or _dt.datetime.now().strftime("%Y%m%d-%H%M%S")
        self.wait_timeout = wait_timeout
        self.poll = poll
        self.clock = clock
        self.sleep = sleep
        self.report = Report(run_id=self.run_id, started=_dt.datetime.now().isoformat(timespec="seconds"))
        self.url: str | None = None

    # Waiting

    def wait_for(self, device: Device, what: str, check: Callable[[dict], bool], *, sync_both: bool = True,
                 timeout: float | None = None) -> dict:
        """Syncs (both Macs, the other one first) and reads `device` until
        `check` holds."""
        limit = self.wait_timeout if timeout is None else timeout
        deadline = self.clock() + limit
        other = self.partner if device is self.owner else self.owner
        last: dict = {}
        while True:
            if sync_both:
                other.send("sync")
            device.send("sync")
            last = device.send("snapshot")
            if check(last):
                return last
            if self.clock() >= deadline:
                raise LabError(f"{device.name}: still not {what} after {limit:.0f} s "
                               f"(phase {last.get('phase')}, sync {json.dumps(last.get('sync'))}, "
                               f"error {last.get('lastError')})")
            self.sleep(self.poll)

    def wait_phase(self, device: Device, phases: set[str], timeout: float | None = None, sync_both: bool = False) -> dict:
        return self.wait_for(device, f"in phase {sorted(phases)}", lambda s: s.get("phase") in phases,
                             sync_both=sync_both, timeout=timeout)

    # Running

    def run(self) -> Report:
        steps: list[tuple[str, str, Callable[[], str]]] = [
            ("ready", "Both apps signed in, development environment / 两边已登录、开发环境", self.step_ready),
            ("clean", "Leftovers from earlier runs removed / 清掉上次留下的", self.step_clean),
            ("seed", "Synthetic trips on both Macs / 两边放入虚拟旅程", self.step_seed),
            ("invite", "Owner invites the partner / 发邀请", self.step_invite),
            ("accept", "Partner accepts the link in code / 对方接受", self.step_accept),
            ("joined", "Owner sees the partner joined / 看到「已加入」", self.step_joined),
            ("arrived", "Shared trip arrives with previews / 共享旅程和预览图到达", self.step_arrived),
            ("partner-memory", "Partner's memory reaches the owner / 她写的回忆到你这边", self.step_partner_memory),
            ("owner-memory", "Owner's memory reaches the partner / 你写的回忆到她那边", self.step_owner_memory),
            ("rename", "Owner renames the trip / 改旅程名", self.step_rename),
            ("share-more", "A second trip is shared / 再共享一个旅程", self.step_share_more),
            ("unshare", "The second trip is unshared / 取消共享这个旅程", self.step_unshare),
            ("private", "Unshared and own trips never cross / 没共享的不会过去", self.step_private),
            ("leave", "Partner leaves; owner keeps her words / 对方退出，她写的话留在你这边", self.step_leave),
            ("stop", "Owner stops sharing / 停止共享", self.step_stop),
        ]
        failed = False
        for name, title, action in steps:
            step = Step(name=name, title=title)
            self.report.steps.append(step)
            if failed:
                step.status = "skipped"
                continue
            started = self.clock()
            try:
                step.detail = action() or ""
                step.status = "passed"
            except (LabError, OSError) as error:
                step.status = "failed"
                step.detail = str(error)
                failed = True
            step.seconds = self.clock() - started
        self.cleanup()
        return self.report

    def cleanup(self) -> None:
        for device in (self.owner, self.partner):
            try:
                device.send("wipeCloud")
            except (LabError, OSError) as error:
                self.report.notes.append(f"cleanup on {device.name}: {error}")

    # Steps

    def step_ready(self) -> str:
        out = []
        for device in (self.owner, self.partner):
            deadline = self.clock() + 120
            status = device.send("ping")
            while status.get("phase") in {"checking", None} and self.clock() < deadline:
                self.sleep(self.poll)
                status = device.send("ping")
            if status.get("phase") in {"checking", None}:
                raise LabError(f"{device.name}: still checking iCloud after 120 s (error {status.get('lastError')})")
            if status.get("environment") != "development":
                raise LabError(f"{device.name}: the build uses CloudKit environment {status.get('environment')!r}, "
                               "not development; build it with sharing_lab.py build")
            if status.get("phase") in {"unavailable", "signedOut"}:
                raise LabError(f"{device.name}: phase {status.get('phase')}: the account is not signed in to "
                               "iCloud, or the build has no iCloud entitlement")
            out.append(f"{device.name} {status.get('phase')}")
        return ", ".join(out)

    def step_clean(self) -> str:
        for device in (self.owner, self.partner):
            device.send("wipeCloud")
        for device in (self.owner, self.partner):
            self.wait_phase(device, {"notShared"}, timeout=60)
        return ""

    def step_seed(self) -> str:
        owner = self.owner.send("seed", trips=json.dumps(OWNER_TRIPS))
        partner = self.partner.send("seed", trips=json.dumps(PARTNER_TRIPS))
        return f"owner {len(owner.get('trips', []))} trips, partner {len(partner.get('trips', []))}"

    def step_invite(self) -> str:
        result = self.owner.send("invite", account=self.partner_account, trips="lab-trip-1")
        self.url = result.get("url")
        if not self.url:
            raise LabError("owner: the invitation gave no link")
        if result.get("phase") not in {"invited", "sharedOwner"}:
            raise LabError(f"owner: phase {result.get('phase')} after inviting")
        return "link made"

    def step_accept(self) -> str:
        assert self.url
        result = self.partner.send("accept", url=self.url)
        if result.get("phase") != "sharedPartner":
            raise LabError(f"partner: phase {result.get('phase')} after accepting "
                           f"(joining {result.get('joining')}, error {result.get('lastError')})")
        return ""

    def step_joined(self) -> str:
        # The lab syncs as the Sync now button does and never relaunches, so
        # this passes only if the owner's Mac shows her joining by itself.
        try:
            self.wait_phase(self.owner, {"sharedOwner"}, sync_both=True)
        except LabError as error:
            raise LabError(f"{error}; the owner's Mac did not show her joining without a relaunch") from error
        return ""

    def step_arrived(self) -> str:
        def ok(s: dict) -> bool:
            t = trip(s, "lab-trip-1")
            return bool(t) and len(t["photos"]) == 3 and t["fromPartner"] == 3 and t["partnerPreviews"] == 3
        self.wait_for(self.partner, "showing Lab Trip 1 with 3 photos and previews", ok)
        return ""

    def step_partner_memory(self) -> str:
        text = f"Lab memory from the partner {self.run_id}"
        self.partner.send("writeMemory", photo="lab-trip-1-p0", text=text)
        self.wait_for(self.owner, "showing the partner's memory",
                      lambda s: any(m.get("photo") == "lab-trip-1-p0" and m.get("mine") is False
                                    for m in memories(s, text=text)))
        return ""

    def step_owner_memory(self) -> str:
        text = f"Lab memory from the owner {self.run_id}"
        self.owner.send("writeMemory", photo="lab-trip-1-p1", text=text)
        self.wait_for(self.partner, "showing the owner's memory",
                      lambda s: any(m.get("photo") == "lab-trip-1-p1" and m.get("mine") is False
                                    for m in memories(s, text=text)))
        return ""

    def step_rename(self) -> str:
        name = f"Lab Trip 1 {self.run_id}"
        self.owner.send("renameTrip", trip="lab-trip-1", name=name)
        self.wait_for(self.partner, "showing the new trip name",
                      lambda s: (trip(s, "lab-trip-1") or {}).get("name") == name)
        return ""

    def step_share_more(self) -> str:
        result = self.owner.send("shareTrip", trip="lab-trip-2")
        if "lab-trip-2" not in result.get("sharedTrips", []):
            raise LabError(f"owner: Lab Trip 2 is not in the shared trips after sharing it (phase {result.get('phase')})")
        self.wait_for(self.partner, "showing Lab Trip 2",
                      lambda s: len((trip(s, "lab-trip-2") or {}).get("photos", [])) == 2)
        return ""

    def step_unshare(self) -> str:
        result = self.owner.send("unshareTrip", trip="lab-trip-2")
        if "lab-trip-2" in result.get("sharedTrips", []):
            raise LabError("owner: Lab Trip 2 is still in the shared trips after unsharing it")
        self.wait_for(self.partner, "without Lab Trip 2", lambda s: trip(s, "lab-trip-2") is None)
        return ""

    def step_private(self) -> str:
        owner = self.owner.send("snapshot")
        partner = self.partner.send("snapshot")
        problems = []
        if trip(partner, "lab-private"):
            problems.append("the partner sees the owner's unshared trip")
        if trip(owner, "lab-partner-own"):
            problems.append("the owner sees the partner's own trip")
        if problems:
            raise LabError("; ".join(problems))
        return ""

    def step_leave(self) -> str:
        self.partner.send("leave")
        self.wait_for(self.partner, "without the shared trip after leaving",
                      lambda s: s.get("phase") == "notShared" and trip(s, "lab-trip-1") is None, sync_both=False,
                      timeout=120)
        text = f"Lab memory from the partner {self.run_id}"
        owner = self.wait_for(self.owner, "back to waiting for a partner",
                              lambda s: s.get("phase") in {"invited", "notShared"})
        if not memories(owner, text=text):
            raise LabError("owner: the partner's memory is gone after she left")
        return f"owner phase {owner.get('phase')}"

    def step_stop(self) -> str:
        result = self.owner.send("stopSharing")
        if result.get("phase") != "notShared":
            raise LabError(f"owner: phase {result.get('phase')} after stopping")
        return ""


# MARK: The machines


def run(cmd: list[str], *, check: bool = True, capture: bool = False, timeout: float | None = None,
        input_text: str | None = None, env: dict | None = None) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, check=check, text=True, capture_output=capture, timeout=timeout,
                          input=input_text, env=env)


@dataclass
class Lab:
    root: Path
    config: dict

    @classmethod
    def load(cls, root: Path) -> "Lab":
        path = root / "config.json"
        if not path.exists():
            raise SystemExit(f"No config at {path}. Run: sharing_lab.py init")
        config = json.loads(path.read_text())
        # Only the partner's sign-in name is used: the owner invites it.
        account = config.get("partner", {}).get("account", "")
        if not account or account.startswith("APPLE-ACCOUNT"):
            raise SystemExit(f"Fill in partner.account in {path}")
        return cls(root=root, config=config)

    def vm(self, role: str) -> str:
        return self.config[role]["vm"]

    def mailbox(self, role: str) -> Path:
        return self.root / "mailbox" / role

    @property
    def key(self) -> Path:
        return self.root / "ssh" / "id_ed25519"

    @property
    def app(self) -> Path:
        return self.root / "build" / "Build" / "Products" / "Debug" / "Moments.app"

    # tart

    def tart(self, *args: str, capture: bool = False, check: bool = True) -> subprocess.CompletedProcess:
        if not shutil.which("tart"):
            raise SystemExit("tart is not installed: brew install cirruslabs/cli/tart")
        return run(["tart", *args], capture=capture, check=check)

    def running(self, role: str) -> bool:
        listing = self.tart("list", "--format", "json", capture=True).stdout
        for vm in json.loads(listing or "[]"):
            if vm.get("Name") == self.vm(role):
                return vm.get("State") == "running" or vm.get("Running") is True
        return False

    def start(self, role: str, *, window: bool = False) -> None:
        """Starts the machine (without a window unless asked) and waits
        until it takes SSH connections."""
        if not self.running(role):
            self.mailbox(role).mkdir(parents=True, exist_ok=True)
            cmd = ["tart", "run", self.vm(role), f"--dir=lab:{self.mailbox(role)}"]
            if not window:
                cmd.insert(3, "--no-graphics")
            log = (self.root / "logs" / f"tart-{role}.log")
            log.parent.mkdir(parents=True, exist_ok=True)
            subprocess.Popen(cmd, stdout=log.open("a"), stderr=subprocess.STDOUT, start_new_session=True)
        self.wait_ssh(role)

    def wait_ssh(self, role: str, timeout: float = 180.0) -> None:
        """A fresh machine has an address before its SSH server listens."""
        deadline = time.monotonic() + timeout
        address = self.ip(role, wait=int(timeout))
        while True:
            try:
                with socket.create_connection((address, 22), timeout=5):
                    return
            except OSError:
                if time.monotonic() >= deadline:
                    raise LabError(f"{role}: {self.vm(role)} takes no SSH connections after {timeout:.0f} s "
                                   "(is Remote Login on in the image?)")
                time.sleep(2)

    def stop(self, role: str) -> None:
        if self.running(role):
            self.tart("stop", self.vm(role), check=False)

    def ip(self, role: str, wait: int = 60) -> str:
        return self.tart("ip", "--wait", str(wait), self.vm(role), capture=True).stdout.strip()

    # ssh

    def ssh_base(self, role: str) -> list[str]:
        return ["ssh", "-i", str(self.key), "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null",
                "-o", "LogLevel=ERROR", "-o", "BatchMode=yes", f"{self.config.get('vm_user', 'admin')}@{self.ip(role)}"]

    def ssh(self, role: str, command: str, *, capture: bool = False, check: bool = True,
            timeout: float | None = 300) -> subprocess.CompletedProcess:
        return run(self.ssh_base(role) + [command], capture=capture, check=check, timeout=timeout)

    def authorize(self, role: str) -> None:
        """Puts the lab's own key on the machine, using the image's password
        once. The owner's own SSH keys are never used or touched."""
        if self.key.exists() and run(self.ssh_base(role) + ["true"], check=False, capture=True, timeout=60).returncode == 0:
            return
        if not self.key.exists():
            self.key.parent.mkdir(parents=True, exist_ok=True)
            run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", "moments-sharing-lab", "-f", str(self.key)])
        askpass = self.root / "ssh" / "askpass.sh"
        askpass.write_text("#!/bin/sh\necho admin\n")
        askpass.chmod(0o700)
        env = dict(os.environ, SSH_ASKPASS=str(askpass), SSH_ASKPASS_REQUIRE="force", DISPLAY=":0")
        pub = self.key.with_suffix(".pub").read_text()
        user = self.config.get("vm_user", "admin")
        run(["ssh", "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null", "-o", "LogLevel=ERROR",
             f"{user}@{self.ip(role)}",
             "mkdir -p ~/.ssh && chmod 700 ~/.ssh && cat >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys"],
            input_text=pub, env=env)

    # The app inside a machine

    def deploy(self, role: str) -> None:
        if not self.app.exists():
            raise LabError(f"No build at {self.app}. Run: sharing_lab.py build")
        target = f"{self.config.get('vm_user', 'admin')}@{self.ip(role)}:Applications/"
        self.ssh(role, "mkdir -p ~/Applications && rm -rf ~/Applications/Moments.app")
        run(["rsync", "-a", "-e", " ".join(shlex.quote(p) for p in self.ssh_base(role)[:-1]), str(self.app), target])

    def reset_app(self, role: str) -> None:
        """Quits Moments in the machine and forgets its library and settings,
        so each run starts from an empty library."""
        script = " ; ".join([
            "osascript -e 'tell application id \"%s\" to quit' >/dev/null 2>&1 || true" % BUNDLE_ID,
            "sleep 2",
            "pkill -x Moments || true",
            "rm -rf ~/Library/Application\\ Support/Moments ~/Library/Application\\ Support/Moments\\ Sharing\\ Lab",
            "rm -rf ~/Library/Saved\\ Application\\ State/%s.savedState" % BUNDLE_ID,
            "defaults delete %s >/dev/null 2>&1 || true" % BUNDLE_ID,
        ])
        self.ssh(role, script)

    def launch(self, role: str) -> None:
        self.ssh(role, "open -n ~/Applications/Moments.app --args -MomentsSharingLab %s" % shlex.quote(GUEST_LAB))

    def collect_logs(self, role: str, folder: Path, minutes: int) -> None:
        result = self.ssh(role, "log show --last %dm --style compact --predicate 'process == \"Moments\"' | tail -n 20000"
                          % minutes, capture=True, check=False, timeout=600)
        (folder / f"{role}-app.log").write_text(result.stdout or result.stderr or "")

    def udid(self, role: str) -> str:
        out = self.ssh(role, "system_profiler SPHardwareDataType", capture=True).stdout
        for line in out.splitlines():
            if "Provisioning UDID" in line:
                return line.split(":", 1)[1].strip()
        raise SystemExit(f"{role}: no Provisioning UDID in system_profiler output")


def build_command(repo: Path, derived: Path, team: str | None) -> list[str]:
    """A development-signed debug build with the iCloud entitlement, so the
    app talks to CloudKit's development environment."""
    cmd = [
        "xcodebuild", "-project", str(repo / "macos" / "Moments.xcodeproj"), "-scheme", "Moments",
        "-configuration", "Debug", "-destination", "platform=macOS", "-derivedDataPath", str(derived),
        "-allowProvisioningUpdates",
        "MOMENTS_ENTITLEMENTS=Config/Moments.entitlements", "MOMENTS_HARDENED_RUNTIME=YES",
        "MOMENTS_APS_ENVIRONMENT=development",
        "CODE_SIGNING_ALLOWED=YES", "CODE_SIGNING_REQUIRED=YES", "CODE_SIGN_IDENTITY=Apple Development",
        "CODE_SIGN_STYLE=Automatic",
    ]
    if team:
        cmd.append(f"DEVELOPMENT_TEAM={team}")
    cmd.append("build")
    return cmd


# MARK: Commands


def cmd_init(args) -> None:
    root = args.root
    root.mkdir(parents=True, exist_ok=True)
    path = root / "config.json"
    if path.exists():
        print(f"{path} exists; left as it is")
        return
    path.write_text(json.dumps(CONFIG_TEMPLATE, indent=2) + "\n")
    print(f"Wrote {path}. Fill in partner.account: the email or phone number the partner's Apple Account signs in with.")


def cmd_create(args) -> None:
    lab = Lab.load(args.root)
    existing = lab.tart("list", "--format", "json", capture=True).stdout
    names = {vm.get("Name") for vm in json.loads(existing or "[]")}
    for role in ("owner", "partner"):
        name = lab.vm(role)
        if name in names:
            print(f"{name} exists")
            continue
        lab.tart("clone", lab.config["image"], name)
        lab.tart("set", name, "--cpu", str(lab.config.get("cpu", 4)), "--memory", str(lab.config.get("memory_mb", 6144)))
        print(f"{name} created")
    print("Next: sharing_lab.py signin owner (and partner): sign in to the Apple Account in the window.")


def cmd_signin(args) -> None:
    lab = Lab.load(args.root)
    # A machine running without a window cannot show one: restart it.
    lab.stop(args.role)
    lab.start(args.role, window=True)
    lab.authorize(args.role)
    print(f"{lab.vm(args.role)} is open in a window. In it: System Settings › Sign in, with the {args.role}'s test "
          "Apple Account. Then turn off Photos, iCloud Drive, Passwords and Find My in iCloud settings. "
          "Close the window (or run: sharing_lab.py stop) when done.")


def cmd_udid(args) -> None:
    lab = Lab.load(args.root)
    for role in ("owner", "partner"):
        was_running = lab.running(role)
        try:
            lab.start(role)
            lab.authorize(role)
            print(f"{role}: {lab.udid(role)}")
        finally:
            if not was_running:
                lab.stop(role)


def cmd_build(args) -> None:
    lab = Lab.load(args.root)
    run(["xcodegen", "generate", "--spec", str(args.repo / "macos" / "project.yml")])
    derived = lab.root / "build"
    run(build_command(args.repo, derived, args.team or lab.config.get("team")))
    entitlements = run(["codesign", "-d", "--entitlements", ":-", str(lab.app)], capture=True, check=False).stdout
    if "icloud-container-identifiers" not in entitlements:
        raise SystemExit("The build has no iCloud entitlement; check signing (Local.xcconfig / Xcode account).")
    print(f"Built {lab.app}")


def cmd_stop(args) -> None:
    lab = Lab.load(args.root)
    for role in ("owner", "partner"):
        lab.stop(role)


def cmd_scenario(args) -> int:
    lab = Lab.load(args.root)
    return run_scenario(lab, args, launch=False)


def cmd_run(args) -> int:
    lab = Lab.load(args.root)
    if not args.no_build:
        cmd_build(args)
    return run_scenario(lab, args, launch=True)


ROLES = ("owner", "partner")
SETUP_TITLE = "Machines up, app deployed and listening / 虚拟机启动、App 部署并开始听命令"


def prepare(lab, devices: dict[str, Device], *, launch: bool, window: bool = False) -> str:
    """Gets both apps listening. With `launch`, each machine is started,
    the app reset, deployed and launched with an empty mailbox; without it,
    the apps already running are asked for a ping (their hello stays)."""
    hellos = {}
    if launch:
        for role in ROLES:
            lab.start(role, window=window)
            lab.authorize(role)
            lab.reset_app(role)
            lab.deploy(role)
            devices[role].reset()
            lab.launch(role)
        for role in ROLES:
            hellos[role] = devices[role].wait_hello(timeout=180)
    else:
        for role in ROLES:
            devices[role].read_hello()  # raises if the app refused the lab
            devices[role].clear()
            hellos[role] = devices[role].send("ping")
    return ", ".join(f"{role} {hellos[role].get('phase')}" for role in ROLES)


def write_results(lab, report: Report, devices: dict[str, Device], redactor: Redactor, *,
                  log_minutes: int | None) -> Path:
    """The report, the transcript and (after a launch) each app's log, with
    the partner's sign-in name taken out of all of them, also copied to
    `results_copy` when set."""
    out = lab.root / "results" / report.run_id
    out.mkdir(parents=True, exist_ok=True)
    (out / "report.json").write_text(json.dumps(report.to_json(), indent=2, ensure_ascii=False) + "\n")
    (out / "summary.md").write_text(report.to_markdown())
    (out / "transcript.json").write_text(json.dumps({role: devices[role].transcript for role in ROLES},
                                                    indent=2, ensure_ascii=False) + "\n")
    if log_minutes is not None:
        for role in ROLES:
            try:
                lab.collect_logs(role, out, log_minutes)
            except (LabError, subprocess.SubprocessError, OSError, SystemExit) as error:
                (out / f"{role}-app.log").write_text(f"log collection failed: {error}\n")
    redactor.folder(out)
    copy_to = lab.config.get("results_copy")
    if copy_to:
        shutil.copytree(out, Path(copy_to).expanduser() / report.run_id, dirs_exist_ok=True)
    return out


def run_scenario(lab, args, *, launch: bool, poll: float = 0.25, step_poll: float = 3.0) -> int:
    """Gets the apps listening, runs the scenario and writes the report.
    Whatever fails, a report is written and (after a launch) the machines
    are stopped, so nothing runs on all night."""
    started = time.monotonic()
    account = lab.config["partner"]["account"]
    redactor = Redactor(account)
    devices = {role: Device(role, lab.mailbox(role), poll=poll) for role in ROLES}
    scenario = Scenario(devices["owner"], devices["partner"], account, wait_timeout=args.wait, poll=step_poll)
    report = scenario.report
    setup = Step(name="setup", title=SETUP_TITLE)
    report.steps.append(setup)
    out = None
    try:
        try:
            setup.detail = prepare(lab, devices, launch=launch, window=getattr(args, "window", False))
            setup.status = "passed"
        except (LabError, subprocess.SubprocessError, OSError, SystemExit) as error:
            setup.status = "failed"
            setup.detail = str(error)
        setup.seconds = time.monotonic() - started
        if setup.status == "passed":
            scenario.run()
    finally:
        minutes = int((time.monotonic() - started) / 60) + 5
        try:
            out = write_results(lab, report, devices, redactor, log_minutes=minutes if launch else None)
        finally:
            if launch and not getattr(args, "keep_running", False):
                for role in ROLES:
                    try:
                        lab.stop(role)
                    except (subprocess.SubprocessError, OSError, SystemExit) as error:
                        print(f"stopping {role}: {error}", file=sys.stderr)
    print(redactor.text(report.to_markdown()))
    print(f"Report: {out}")
    return 0 if report.passed else 1


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--root", type=Path, default=DEFAULT_ROOT, help="lab folder (config, builds, results)")
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("init", help="write a config template").set_defaults(func=cmd_init)
    sub.add_parser("create", help="make the two virtual Macs").set_defaults(func=cmd_create)
    p = sub.add_parser("signin", help="open one virtual Mac in a window to sign in")
    p.add_argument("role", choices=["owner", "partner"])
    p.set_defaults(func=cmd_signin)
    sub.add_parser("udid", help="print the machines' provisioning UDIDs to register").set_defaults(func=cmd_udid)
    for name, func, help_text in (("build", cmd_build, "development-signed debug build"),
                                  ("run", cmd_run, "build, start, deploy and run the scenario"),
                                  ("scenario", cmd_scenario, "run the scenario against apps already listening")):
        p = sub.add_parser(name, help=help_text)
        p.add_argument("--repo", type=Path, default=REPO)
        p.add_argument("--team", default=None)
        p.add_argument("--wait", type=float, default=300.0, help="seconds each step waits for the other Mac")
        p.add_argument("--no-build", action="store_true")
        p.add_argument("--keep-running", action="store_true")
        p.add_argument("--window", action="store_true",
                       help="start the machines in windows (to answer a prompt inside one)")
        p.set_defaults(func=func)
    sub.add_parser("stop", help="stop both virtual Macs").set_defaults(func=cmd_stop)
    args = parser.parse_args(argv)
    result = args.func(args)
    return result if isinstance(result, int) else 0


if __name__ == "__main__":
    sys.exit(main())
