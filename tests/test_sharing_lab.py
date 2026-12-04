"""The sharing lab's script: mailbox, scenario and report, against two fake
apps that answer through the same folders as the real one and share a fake
cloud. No Mac, no iCloud: this checks the script's own logic on Linux."""
from pathlib import Path
from types import SimpleNamespace
import contextlib
import importlib.util
import io
import json
import subprocess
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
        phase = 'checking' if 'stuck-checking' in self.faults else self.phase
        return {'phase': phase, 'environment': 'development', 'sharedTrips': sorted(self.shared),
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
            if 'share-noop' not in self.faults:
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
            if 'refuse-accept-quoting-the-account' in self.faults:
                # Apple's errors may quote the address, in any case.
                raise RuntimeError(f'refused: {self.account.upper()} is not a participant')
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

    def scenario(self, owner, partner, **kwargs):
        return lab.Scenario(owner, partner, 'partner@example.invalid', run_id='test', wait_timeout=2, poll=0.01,
                            **kwargs)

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

    def test_an_app_still_checking_icloud_fails_the_first_step(self):
        owner, partner = self.start(owner_faults={'stuck-checking'})
        ticks = iter(range(0, 100000, 10))
        report = self.scenario(owner, partner, clock=lambda: next(ticks), sleep=lambda _: None).run()
        self.assertEqual(report.steps[0].status, 'failed')
        self.assertIn('still checking iCloud', report.steps[0].detail)

    def test_sharing_a_trip_that_changes_nothing_fails_at_once(self):
        owner, partner = self.start(owner_faults={'share-noop'})
        report = self.scenario(owner, partner).run()
        failed = next(s for s in report.steps if s.status == 'failed')
        self.assertEqual(failed.name, 'share-more')
        self.assertIn('not in the shared trips', failed.detail)

    def test_the_partners_account_stays_out_of_the_transcript(self):
        owner, partner = self.start()
        self.scenario(owner, partner).run()
        text = json.dumps(owner.transcript)
        self.assertNotIn('partner@example.invalid', text)
        self.assertIn('<redacted>', text)


class FakeLab:
    """Stands in for the test users and their helpers: `launch` starts a
    fake app on the mailbox, and any step can be made to fail."""

    def __init__(self, root, account='partner@example.invalid', faults=None, fail=None, results_copy=''):
        self.root = Path(root)
        self.config = {'partner': {'account': account}, 'results_copy': results_copy}
        self.cloud = FakeCloud()
        self.faults = faults or {}
        self.fail = fail or {}
        self.apps = []
        self.calls = []

    def mailbox(self, role):
        return self.root / 'mailbox' / role

    def _step(self, name, role=None):
        self.calls.append((name, role))
        if name in self.fail and self.fail[name] in (role, None):
            if name == 'check_helper':
                raise lab.LabError(f"{role}: the test user is not logged in")
            raise subprocess.CalledProcessError(1, ['ditto', name])

    def setup_shared(self):
        self._step('setup_shared')

    def check_helper(self, role, wait=0):
        self._step('check_helper', role)

    def deploy(self):
        self._step('deploy')

    def launch(self, role):
        self._step('launch', role)
        self.start_app(role)

    def start_app(self, role):
        app = FakeApp(self.mailbox(role), role, self.cloud, account=self.config['partner']['account'],
                      faults=self.faults.get(role, ()))
        app.start()
        self.apps.append(app)
        return app

    def collect_logs(self, role, folder, minutes):
        self._step('collect_logs', role)
        account = self.config['partner']['account']
        (folder / f'{role}-app.log').write_text(f'Moments: sharing with {account.upper()}\n')

    def stop(self, role):
        self._step('stop', role)


class RunTests(unittest.TestCase):
    """`run` and `scenario` end to end with fake test users: a report is
    always written, both apps are always quit, and the partner's sign-in
    name is in no file and not on the screen."""

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.args = SimpleNamespace(wait=2.0, keep_running=False, window=False)
        self.lab = None

    def tearDown(self):
        for app in self.lab.apps if self.lab else []:
            app.stopped.set()
            app.join(timeout=2)
        self.temp.cleanup()

    def run_lab(self, *, launch=True):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = lab.run_scenario(self.lab, self.args, launch=launch, poll=0.005, step_poll=0.01)
        return code, out.getvalue()

    def report(self):
        [folder] = (self.root / 'results').iterdir()
        return folder, json.loads((folder / 'report.json').read_text())

    def test_a_run_passes_and_quits_both_apps(self):
        self.lab = FakeLab(self.root)
        code, printed = self.run_lab()
        folder, report = self.report()
        self.assertEqual(code, 0, printed)
        self.assertTrue(report['passed'])
        self.assertEqual(report['steps'][0]['name'], 'setup')
        self.assertEqual({f.name for f in folder.iterdir()},
                         {'report.json', 'summary.md', 'transcript.json', 'owner-app.log', 'partner-app.log'})
        self.assertIn(('stop', 'owner'), self.lab.calls)
        self.assertIn(('stop', 'partner'), self.lab.calls)

    def test_scenario_mode_uses_the_apps_already_listening(self):
        self.lab = FakeLab(self.root)
        for role in ('owner', 'partner'):
            self.lab.start_app(role)
            lab.Device(role, self.lab.mailbox(role), poll=0.005).wait_hello(timeout=5)
        code, printed = self.run_lab(launch=False)
        _, report = self.report()
        self.assertEqual(code, 0, printed)
        self.assertTrue(report['passed'])
        self.assertNotIn('launch', [name for name, _ in self.lab.calls])
        self.assertNotIn('stop', [name for name, _ in self.lab.calls])

    def test_a_failed_deploy_still_writes_a_report_and_quits_both_apps(self):
        self.lab = FakeLab(self.root, fail={'deploy': None})
        code, printed = self.run_lab()
        _, report = self.report()
        self.assertEqual(code, 1)
        self.assertFalse(report['passed'])
        self.assertEqual(report['steps'][0]['status'], 'failed')
        self.assertIn('ditto', report['steps'][0]['detail'])
        self.assertEqual(len(report['steps']), 1)
        self.assertIn(('stop', 'owner'), self.lab.calls)
        self.assertIn(('stop', 'partner'), self.lab.calls)
        self.assertIn('FAILED', printed)

    def test_a_test_user_not_logged_in_stops_before_anything_starts(self):
        self.lab = FakeLab(self.root, fail={'check_helper': 'partner'})
        code, _ = self.run_lab()
        _, report = self.report()
        self.assertEqual(code, 1)
        self.assertIn('not logged in', report['steps'][0]['detail'])
        self.assertNotIn('launch', [name for name, _ in self.lab.calls])

    def test_an_app_that_refuses_the_lab_fails_setup_with_its_reason(self):
        self.lab = FakeLab(self.root)
        mailbox = self.lab.mailbox('owner')
        mailbox.mkdir(parents=True)
        (mailbox / 'hello.json').write_text(json.dumps({'refused': 'the lab runs only inside a virtual Mac'}))
        code, _ = self.run_lab(launch=False)
        _, report = self.report()
        self.assertEqual(code, 1)
        self.assertIn('only inside a virtual Mac', report['steps'][0]['detail'])

    def test_the_partners_account_is_in_no_file_and_not_printed(self):
        copy = self.root / 'copy'
        self.lab = FakeLab(self.root / 'lab', faults={'partner': {'refuse-accept-quoting-the-account'}},
                           results_copy=str(copy))
        self.root = self.root / 'lab'
        code, printed = self.run_lab()
        self.assertEqual(code, 1)
        account = 'partner@example.invalid'
        files = [p for p in list((self.root / 'results').rglob('*')) + list(copy.rglob('*')) if p.is_file()]
        self.assertEqual(len(files), 10)
        for path in files:
            self.assertNotIn(account, path.read_text().lower(), path)
        self.assertNotIn(account, printed.lower())
        _, report = self.report()
        accept = next(s for s in report['steps'] if s['name'] == 'accept')
        self.assertIn('<redacted> is not a participant', accept['detail'])


class SeedTests(unittest.TestCase):
    def test_the_partners_photos_take_colours_none_of_the_owners_have(self):
        def hues(trips):
            # SharingLab.swift seed: hue (5 * trip index + photo) mod 12.
            return {(5 * t.get('index', i) + p) % 12 for i, t in enumerate(trips) for p in range(t['photos'])}
        self.assertFalse(hues(lab.OWNER_TRIPS) & hues(lab.PARTNER_TRIPS))


class RedactorTests(unittest.TestCase):
    def test_a_phone_number_is_found_however_it_is_written(self):
        redactor = lab.Redactor('+86 138 0013 8000')
        for text in ('+86 138 0013 8000', '+8613800138000', '8613800138000', '(138) 0013-8000', '+86-138-0013-8000'):
            self.assertNotIn('0013', redactor.text(f'no such user {text} here'), text)
        self.assertEqual(redactor.text('photo 42 of 2024'), 'photo 42 of 2024')

    def test_an_email_address_in_any_case(self):
        redactor = lab.Redactor('Partner@Example.invalid')
        self.assertEqual(redactor.text('PARTNER@EXAMPLE.INVALID and partner@example.invalid'),
                         '<redacted> and <redacted>')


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


class AwakeTests(unittest.TestCase):
    def test_a_run_goes_on_under_caffeinate_once(self):
        calls = []
        saved_platform, saved_env = lab.sys.platform, dict(lab.os.environ)
        try:
            lab.sys.platform = 'darwin'
            lab.os.environ.pop('MOMENTS_LAB_AWAKE', None)
            lab.stay_awake(['scripts/sharing_lab.py', 'run', '--no-build'],
                           execv=lambda name, args: calls.append(args), which=lambda name: '/usr/bin/' + name)
            self.assertEqual(calls[0][:2], ['caffeinate', '-ims'])
            self.assertEqual(calls[0][-2:], ['run', '--no-build'])
            # The run inside caffeinate does not wrap itself again.
            lab.stay_awake(['scripts/sharing_lab.py', 'run'], execv=lambda name, args: calls.append(args),
                           which=lambda name: '/usr/bin/' + name)
            self.assertEqual(len(calls), 1)
        finally:
            lab.sys.platform = saved_platform
            lab.os.environ.clear()
            lab.os.environ.update(saved_env)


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
            with contextlib.redirect_stdout(io.StringIO()):
                lab.main(['--root', str(root), 'init'])
            config = json.loads((root / 'config.json').read_text())
            self.assertEqual(set(config), set(lab.CONFIG_TEMPLATE))
            with self.assertRaises(SystemExit) as caught:
                lab.Lab.load(root)
            self.assertIn('partner.account', str(caught.exception))
            # Setting up the shared folder needs only the users.
            self.assertEqual(lab.Lab.load(root, needs_account=False).user('owner'), 'momentsowner')
            config['partner']['account'] = 'partner@example.invalid'
            config['shared'] = str(root / 'shared')
            (root / 'config.json').write_text(json.dumps(config))
            loaded = lab.Lab.load(root)
            self.assertEqual(loaded.mailbox('partner'), root / 'shared' / 'partner')


class HelperTests(unittest.TestCase):
    """The script's side of the helper in each test user: its heartbeat and
    its requests, against a fake helper answering through the same files."""

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        root = Path(self.temp.name)
        self.now = [1000.0]
        config = {'owner': {'user': 'labowner'}, 'partner': {'user': 'labpartner', 'account': 'x@example.invalid'},
                  'shared': str(root / 'shared')}
        self.lab = lab.Lab(root=root, config=config, clock=lambda: self.now[0], sleep=self.tick)
        for role in lab.ROLES:
            (self.lab.control(role)).mkdir(parents=True)
        self.answers = {}

    def tearDown(self):
        self.temp.cleanup()

    def tick(self, seconds):
        """Each wait, the fake helper answers what it was asked."""
        self.now[0] += seconds
        for role in lab.ROLES:
            for request in self.lab.control(role).glob('*.request'):
                name = request.name[:-len('.request')]
                request.unlink()
                (self.lab.control(role) / f'{name}.done').write_text(self.answers.get(name, 'ok') + '\n')

    def beat(self, role, user, age):
        (self.lab.mailbox(role) / 'helper.json').write_text(json.dumps({'user': user, 'time': self.now[0] - age}))

    def test_a_fresh_heartbeat_from_the_right_user_is_ready(self):
        self.beat('owner', 'labowner', age=5)
        self.assertEqual(self.lab.check_helper('owner')['user'], 'labowner')

    def test_no_stale_or_foreign_heartbeat_is_ready(self):
        with self.assertRaises(lab.LabError) as caught:
            self.lab.check_helper('partner')
        self.assertIn("'labpartner' is not logged in", str(caught.exception))
        self.beat('partner', 'labpartner', age=600)
        with self.assertRaises(lab.LabError):
            self.lab.check_helper('partner')
        self.beat('partner', 'someoneelse', age=1)
        with self.assertRaises(lab.LabError) as caught:
            self.lab.check_helper('partner')
        self.assertIn('someoneelse', str(caught.exception))

    def test_a_request_waits_for_the_helpers_answer(self):
        self.assertEqual(self.lab.ask('owner', 'launch'), 'ok')
        self.answers['launch'] = 'error: no build at the shared folder'
        with self.assertRaises(lab.LabError) as caught:
            self.lab.launch('partner')
        self.assertIn('no build', str(caught.exception))

    def test_a_helper_that_never_answers_times_out(self):
        self.tick = lambda seconds: self.now.__setitem__(0, self.now[0] + seconds)
        silent = lab.Lab(root=self.lab.root, config=self.lab.config, clock=lambda: self.now[0], sleep=self.tick)
        with self.assertRaises(lab.LabError) as caught:
            silent.ask('owner', 'quit', timeout=10)
        self.assertIn('no answer', str(caught.exception))

    def test_deploy_without_a_build_says_how_to_make_one(self):
        with self.assertRaises(lab.LabError) as caught:
            self.lab.deploy()
        self.assertIn('sharing_lab.py build', str(caught.exception))


STUBS = {
    # macOS tools the helper calls, stood in for on Linux. Each records its
    # arguments; `open` starts a "Moments" that pgrep then finds.
    'stat': 'echo "$STUB_SHARED_OWNER"',
    'launchctl': 'echo "launchctl $*" >> "$STUB/calls"',
    'open': 'echo "open $*" >> "$STUB/calls"; echo 4242 > "$STUB/running"',
    'pgrep': '[ -f "$STUB/running" ] && cat "$STUB/running"; true',
    'osascript': 'rm -f "$STUB/running"',
    'pkill': 'rm -f "$STUB/running"',
    'ditto': 'cp -R "$1" "$2"',
    'defaults': 'echo "defaults $*" >> "$STUB/calls"',
    'log': 'echo "log $*"',
    'sleep': 'exec /bin/sleep 0.05',
}


@unittest.skipUnless(Path('/bin/bash').exists(), 'needs bash')
class HelperScriptTests(unittest.TestCase):
    """scripts/sharing_lab_helper.sh with the macOS tools it calls stubbed:
    install refuses the lab's own user, serve answers launch, logs and quit."""

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        root = Path(self.temp.name)
        self.shared, self.home, self.stub = root / 'shared', root / 'home', root / 'stub'
        bin_dir = self.stub / 'bin'
        bin_dir.mkdir(parents=True)
        for name, body in STUBS.items():
            path = bin_dir / name
            path.write_text('#!/bin/bash\n' + body + '\n')
            path.chmod(0o755)
        for sub in ('owner/control', 'owner/logs', 'build/Moments.app/Contents'):
            (self.shared / sub).mkdir(parents=True)
        (self.shared / 'build/Moments.app/Contents/Info.plist').write_text('synthetic')
        (self.shared / 'helper.sh').write_text((ROOT / 'scripts' / 'sharing_lab_helper.sh').read_text())
        self.home.mkdir()
        self.env = {'PATH': f"{bin_dir}:/usr/bin:/bin", 'HOME': str(self.home), 'STUB': str(self.stub),
                    'MOMENTS_LAB_SHARED': str(self.shared), 'STUB_SHARED_OWNER': 'labrunner'}
        self.served = None

    def tearDown(self):
        if self.served:
            self.served.kill()
            self.served.wait()
        self.temp.cleanup()

    def helper(self, *args, **env):
        return subprocess.run(['/bin/bash', str(self.shared / 'helper.sh'), *args], capture_output=True, text=True,
                              env=dict(self.env, **env), timeout=30)

    def test_install_refuses_the_user_that_runs_the_lab(self):
        me = subprocess.run(['id', '-un'], capture_output=True, text=True).stdout.strip()
        result = self.helper('install', 'owner', STUB_SHARED_OWNER=me)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('Install the helper in a user set aside for the lab', result.stderr)
        self.assertFalse((self.home / 'Library').exists())

    def test_install_marks_the_user_and_loads_the_agent(self):
        result = self.helper('install', 'owner')
        self.assertEqual(result.returncode, 0, result.stderr)
        mark = self.home / 'Library/Application Support/Moments Sharing Lab/lab-user'
        self.assertEqual(mark.read_text().strip(), 'owner')
        plist = (self.home / 'Library/LaunchAgents/com.momentsphotomemory.sharing-lab-helper.plist').read_text()
        self.assertIn('<string>serve</string><string>owner</string>', plist)
        self.assertIn('launchctl bootstrap', (self.stub / 'calls').read_text())
        self.assertNotEqual(self.helper('install', 'someone').returncode, 0)

    def ask(self, name, argument=''):
        control = self.shared / 'owner' / 'control'
        (control / f'{name}.request').write_text(argument)
        done = control / f'{name}.done'
        deadline = time.monotonic() + 20
        while not done.exists() and time.monotonic() < deadline:
            time.sleep(0.05)
        answer = done.read_text().strip()
        done.unlink()
        return answer

    def test_serve_launches_from_an_empty_library_saves_the_log_and_quits(self):
        library = self.home / 'Library/Application Support/Moments'
        library.mkdir(parents=True)
        (library / 'Moments.store').write_text('old run')
        self.served = subprocess.Popen(['/bin/bash', str(self.shared / 'helper.sh'), 'serve', 'owner'],
                                       env=self.env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.assertEqual(self.ask('launch'), 'ok')
        self.assertFalse(library.exists())
        self.assertTrue((self.home / 'Applications/Moments.app/Contents/Info.plist').exists())
        calls = (self.stub / 'calls').read_text()
        self.assertIn(f"open -n -g -j {self.home}/Applications/Moments.app --args -MomentsSharingLab {self.shared}/owner",
                      calls)
        beat = json.loads((self.shared / 'owner' / 'helper.json').read_text())
        self.assertEqual(beat['role'], 'owner')
        self.assertEqual(self.ask('logs', '12'), 'ok')
        self.assertIn('processIdentifier == 4242', (self.shared / 'owner/logs/app.log').read_text())
        self.assertEqual(self.ask('quit'), 'ok')
        self.assertFalse((self.stub / 'running').exists())
        self.assertTrue(self.ask('fly').startswith('error: unknown request'))


if __name__ == '__main__':
    unittest.main()
