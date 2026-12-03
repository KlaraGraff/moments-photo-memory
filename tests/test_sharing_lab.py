"""The sharing lab's script: mailbox, scenario and report, against two fake
apps that answer through the same folders as the real one and share a fake
cloud. No Mac, no iCloud: this checks the script's own logic on Linux."""
from pathlib import Path
import importlib.util
import json
import sys
import tempfile
import threading
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]


def module(name):
    spec = importlib.util.spec_from_file_location(name, ROOT / 'scripts' / f'{name}.py')
    value = importlib.util.module_from_spec(spec)
    # Dataclasses look their module up while the class is made.
    sys.modules[name] = value
    spec.loader.exec_module(value)
    return value


lab = module('sharing_lab')


class FakeCloud:
    """One shared zone: the owner's shared trips and the memories on their
    photos, plus who has accepted."""

    def __init__(self):
        self.lock = threading.Lock()
        self.trips = {}       # id -> {"name", "photos"}
        self.memories = {}    # id -> {"photo", "text", "by"}
        self.invited = None
        self.accepted = False
        self.zone = False


class FakeApp(threading.Thread):
    """Answers lab commands like SharingLabRemote, with sync against FakeCloud.
    `faults` switches off one behaviour to see the script report it."""

    def __init__(self, folder, role, cloud, account, faults=()):
        super().__init__(daemon=True)
        self.mailbox = Path(folder)
        self.role = role
        self.cloud = cloud
        self.account = account
        self.faults = set(faults)
        self.trips = {}
        self.memories = {}
        self.shared = set()
        self.phase = 'notShared'
        self.stopped = threading.Event()
        self.counter = 0

    def run(self):
        (self.mailbox / 'inbox').mkdir(parents=True, exist_ok=True)
        (self.mailbox / 'outbox').mkdir(parents=True, exist_ok=True)
        (self.mailbox / 'hello.json').write_text(json.dumps(self.status()))
        while not self.stopped.is_set():
            for path in sorted((self.mailbox / 'inbox').glob('*.json')):
                command = json.loads(path.read_text())
                try:
                    result, ok, error = self.perform(command['op'], command['args']), True, None
                except Exception as exc:  # noqa: BLE001 - the answer carries it
                    result, ok, error = {}, False, str(exc)
                answer = {'id': command['id'], 'op': command['op'], 'ok': ok, 'error': error,
                          'seconds': 0.0, 'result': result}
                (self.mailbox / 'outbox' / path.name).write_text(json.dumps(answer))
                path.unlink()
            time.sleep(0.005)

    def status(self):
        return {'phase': self.phase, 'environment': 'development', 'sharedTrips': sorted(self.shared),
                'sync': {'pending': 0, 'syncing': False}, 'lastError': None}

    def snapshot(self):
        result = self.status()
        result['trips'] = [
            {'id': tid, 'name': t['name'], 'photos': sorted(t['photos']), 'fromPartner': len(t['photos']) if t['partner'] else 0,
             'partnerPreviews': len(t['photos']) if t['partner'] else 0, 'shared': tid in self.shared}
            for tid, t in sorted(self.trips.items())
        ]
        result['memories'] = [{'id': mid, 'photo': m['photo'], 'text': m['text'], 'mine': m['by'] == self.role}
                              for mid, m in sorted(self.memories.items())]
        return result

    def perform(self, op, args):
        c = self.cloud
        if op == 'ping':
            return self.status()
        if op == 'snapshot':
            return self.snapshot()
        if op == 'seed':
            for spec in json.loads(args['trips']):
                self.trips.setdefault(spec['id'], {'name': spec['name'], 'partner': False,
                                                   'photos': [f"{spec['id']}-p{i}" for i in range(spec['photos'])]})
            return self.snapshot()
        if op == 'writeMemory':
            if not any(args['photo'] in t['photos'] for t in self.trips.values()):
                raise RuntimeError(f"not found: photo {args['photo']}")
            self.counter += 1
            self.memories[f'{self.role}-m{self.counter}'] = {'photo': args['photo'], 'text': args['text'], 'by': self.role}
            return self.snapshot()
        if op == 'renameTrip':
            self.trips[args['trip']]['name'] = args['name']
            return self.snapshot()
        if op in ('shareTrip', 'unshareTrip'):
            (self.shared.add if op == 'shareTrip' else self.shared.discard)(args['trip'])
            return self.status()
        if op == 'invite':
            with c.lock:
                c.zone, c.invited = True, args['account']
            self.shared |= set(args['trips'].split(','))
            self.phase = 'invited'
            result = self.status()
            result['url'] = 'https://www.icloud.com/share/fake'
            return result
        if op == 'accept':
            with c.lock:
                if c.invited != self.account or 'refuse-accept' in self.faults:
                    raise RuntimeError('refused: not invited')
                c.accepted = True
            self.phase = 'sharedPartner'
            return self.status()
        if op == 'sync':
            self.sync()
            return self.status()
        if op == 'leave':
            with c.lock:
                c.accepted = False
            self.phase = 'notShared'
            self.trips = {k: v for k, v in self.trips.items() if not v['partner']}
            return self.status()
        if op == 'stopSharing':
            with c.lock:
                c.zone, c.invited, c.accepted = False, None, False
                c.trips.clear()
                c.memories.clear()
            self.shared.clear()
            self.phase = 'notShared'
            return self.status()
        if op == 'wipeCloud':
            if self.role == 'owner':
                return self.perform('stopSharing', {})
            return self.perform('leave', {})
        raise RuntimeError(f"unknown operation '{op}'")

    def sync(self):
        c = self.cloud
        with c.lock:
            if self.role == 'owner':
                if c.zone and c.accepted:
                    self.phase = 'sharedOwner'
                elif c.zone:
                    self.phase = 'invited'
                if not c.zone:
                    return
                c.trips = {tid: {'name': self.trips[tid]['name'], 'photos': list(self.trips[tid]['photos'])}
                           for tid in self.shared if tid in self.trips}
                shared_photos = {p for t in c.trips.values() for p in t['photos']}
                for mid, m in self.memories.items():
                    if m['by'] == 'owner' and m['photo'] in shared_photos:
                        c.memories[mid] = dict(m)
                if 'drop-partner-memory' not in self.faults:
                    for mid, m in c.memories.items():
                        if m['by'] == 'partner':
                            self.memories[mid] = dict(m)
            elif self.phase == 'sharedPartner' and c.accepted:
                for tid in [k for k, v in self.trips.items() if v['partner'] and k not in c.trips]:
                    del self.trips[tid]
                for tid, t in c.trips.items():
                    self.trips[tid] = {'name': t['name'], 'photos': list(t['photos']), 'partner': True}
                for mid, m in self.memories.items():
                    if m['by'] == 'partner':
                        c.memories[mid] = dict(m)
                for mid, m in c.memories.items():
                    if m['by'] == 'owner':
                        self.memories[mid] = dict(m)


class ScenarioTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.apps = []

    def tearDown(self):
        for app in self.apps:
            app.stopped.set()
            app.join(timeout=2)
        self.temp.cleanup()

    def start(self, owner_faults=(), partner_faults=()):
        cloud = FakeCloud()
        devices = []
        for role, faults in (('owner', owner_faults), ('partner', partner_faults)):
            device = lab.Device(role, self.root / role, answer_timeout=5, poll=0.005)
            device.reset()
            app = FakeApp(self.root / role, role, cloud, account='partner@example.invalid', faults=faults)
            app.start()
            self.apps.append(app)
            device.wait_hello(timeout=5)
            devices.append(device)
        return devices

    def scenario(self, owner, partner):
        return lab.Scenario(owner, partner, 'partner@example.invalid', run_id='test', wait_timeout=2, poll=0.01)

    def test_the_whole_flow_passes(self):
        owner, partner = self.start()
        report = self.scenario(owner, partner).run()
        failed = [(s.name, s.detail) for s in report.steps if s.status != 'passed']
        self.assertEqual(failed, [])
        self.assertTrue(report.passed)
        self.assertEqual([s.name for s in report.steps][:4], ['ready', 'clean', 'seed', 'invite'])
        self.assertIn('✅', report.to_markdown())

    def test_a_memory_that_never_arrives_fails_that_step_and_skips_the_rest(self):
        owner, partner = self.start(owner_faults={'drop-partner-memory'})
        report = self.scenario(owner, partner).run()
        status = {s.name: s.status for s in report.steps}
        self.assertEqual(status['arrived'], 'passed')
        self.assertEqual(status['partner-memory'], 'failed')
        self.assertEqual(status['owner-memory'], 'skipped')
        self.assertEqual(status['stop'], 'skipped')
        failed = next(s for s in report.steps if s.name == 'partner-memory')
        self.assertIn("still not showing the partner's memory", failed.detail)
        self.assertFalse(report.passed)
        # Cleanup still ran on both sides.
        self.assertEqual(owner.transcript[-1]['op'], 'wipeCloud')
        self.assertEqual(partner.transcript[-1]['op'], 'wipeCloud')

    def test_a_refused_accept_carries_the_apps_words(self):
        owner, partner = self.start(partner_faults={'refuse-accept'})
        report = self.scenario(owner, partner).run()
        failed = next(s for s in report.steps if s.status == 'failed')
        self.assertEqual(failed.name, 'accept')
        self.assertIn('refused: not invited', failed.detail)

    def test_the_partners_account_stays_out_of_the_transcript(self):
        owner, partner = self.start()
        self.scenario(owner, partner).run()
        text = json.dumps(owner.transcript)
        self.assertNotIn('partner@example.invalid', text)
        self.assertIn('<redacted>', text)


class DeviceTests(unittest.TestCase):
    def test_no_answer_times_out_with_the_operation_named(self):
        with tempfile.TemporaryDirectory() as temp:
            ticks = iter(range(1000))
            device = lab.Device('owner', Path(temp), answer_timeout=3, poll=0, clock=lambda: next(ticks), sleep=lambda _: None)
            device.reset()
            with self.assertRaises(lab.LabError) as caught:
                device.send('ping')
            self.assertIn('owner ping: no answer', str(caught.exception))
            self.assertTrue((Path(temp) / 'inbox' / '0001.json').exists())

    def test_hello_missing_is_an_error(self):
        with tempfile.TemporaryDirectory() as temp:
            ticks = iter(range(1000))
            device = lab.Device('partner', Path(temp), poll=0, clock=lambda: next(ticks), sleep=lambda _: None)
            device.reset()
            with self.assertRaises(lab.LabError):
                device.wait_hello(timeout=3)


class ToolTests(unittest.TestCase):
    def test_the_build_is_development_signed_with_the_icloud_entitlement(self):
        cmd = lab.build_command(Path('/repo'), Path('/dd'), 'TEAM123')
        self.assertIn('-allowProvisioningUpdates', cmd)
        self.assertIn('MOMENTS_ENTITLEMENTS=Config/Moments.entitlements', cmd)
        self.assertIn('MOMENTS_APS_ENVIRONMENT=development', cmd)
        self.assertIn('-configuration', cmd)
        self.assertEqual(cmd[cmd.index('-configuration') + 1], 'Debug')
        self.assertIn('DEVELOPMENT_TEAM=TEAM123', cmd)
        self.assertNotIn('DEVELOPMENT_TEAM=None', lab.build_command(Path('/repo'), Path('/dd'), None))

    def test_init_writes_a_template_that_load_refuses_until_filled_in(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            lab.main(['--root', str(root), 'init'])
            config = json.loads((root / 'config.json').read_text())
            self.assertEqual(set(config), set(lab.CONFIG_TEMPLATE))
            with self.assertRaises(SystemExit):
                lab.Lab.load(root)
            config['owner']['account'] = 'owner@example.invalid'
            config['partner']['account'] = 'partner@example.invalid'
            (root / 'config.json').write_text(json.dumps(config))
            loaded = lab.Lab.load(root)
            self.assertEqual(loaded.mailbox('partner'), root / 'mailbox' / 'partner')


if __name__ == '__main__':
    unittest.main()
