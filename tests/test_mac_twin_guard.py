from pathlib import Path
import importlib.util
import unittest

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('mac_twin_guard', ROOT / 'scripts' / 'mac_twin_guard.py')
guard = importlib.util.module_from_spec(spec)
spec.loader.exec_module(guard)


def run(i, event='workflow_dispatch', title='macOS manual run [plain]', branch='claude/x',
        status='queued', conclusion=None, created='2026-12-04T10:00:00Z', attempt=1):
    return dict(id=i, event=event, display_title=title, head_branch=branch, status=status,
                conclusion=conclusion, created_at=created, run_attempt=attempt)


PR = dict(event='pull_request', title='Fix a thing')
never = lambda r: False


class Decide(unittest.TestCase):
    def test_pr_run_cancels_waiting_plain_twins_only(self):
        twins = [run(2), run(3, title='macOS manual run [timing]'), run(4, status='in_progress'),
                 run(5, status='completed', conclusion='success')]
        started = lambda r: r['id'] == 4
        cancel, _ = guard.decide(run(1, **PR), twins, started, 'macos.yml')
        self.assertEqual(cancel, [2])

    def test_plain_run_yields_to_active_pr_run(self):
        cancel, why = guard.decide(run(2), [run(1, **PR)], never, 'macos.yml')
        self.assertEqual(cancel, [2])
        self.assertIn('pull request run 1', why[0])

    def test_plain_run_yields_to_older_plain_twin_not_newer(self):
        new = run(2, created='2026-12-04T11:00:00Z')
        old = run(1, created='2026-12-04T10:00:00Z')
        self.assertEqual(guard.decide(new, [old], never, 'macos.yml')[0], [2])
        self.assertEqual(guard.decide(old, [new], never, 'macos.yml')[0], [])

    def test_already_green(self):
        green_pr = run(1, status='completed', conclusion='success', **PR)
        self.assertEqual(guard.decide(run(2), [green_pr], never, 'macos.yml')[0], [2])
        # A pull request runs only the core UI list, so it does not stand in for the whole suite.
        ui = run(2, title='macOS UI tests manual run [plain]')
        self.assertEqual(guard.decide(ui, [green_pr], never, 'ui-tests.yml')[0], [])
        green_ui = run(1, title='macOS UI tests manual run [plain]', status='completed', conclusion='success')
        self.assertEqual(guard.decide(ui, [green_ui], never, 'ui-tests.yml')[0], [2])

    def test_failed_or_cancelled_runs_do_not_count(self):
        others = [run(1, status='completed', conclusion='failure', **PR),
                  run(3, status='completed', conclusion='cancelled')]
        self.assertEqual(guard.decide(run(2), others, never, 'macos.yml')[0], [])

    def test_never_touched(self):
        pr = [run(1, **PR)]
        for r in (run(2, branch='main'), run(2, attempt=2), run(2, title='macOS manual run [timing]'),
                  run(2, title='macOS UI tests manual run [special]'), run(2, event='push', title='x')):
            self.assertEqual(guard.decide(r, pr, never, 'macos.yml')[0], [], r)
        self.assertEqual(guard.decide(run(1, branch='main', **{k: v for k, v in PR.items()}),
                                      [run(2, branch='main')], never, 'macos.yml')[0], [])


class RunNames(unittest.TestCase):
    def test_workflows_mark_plain_manual_runs(self):
        for name in ('macos.yml', 'ui-tests.yml'):
            text = (ROOT / '.github/workflows' / name).read_text()
            line = next(l for l in text.splitlines() if l.startswith('run-name:'))
            self.assertIn("'[plain]'", line)
            self.assertIn("github.event_name == 'workflow_dispatch'", line)

    def test_guard_watches_both_mac_workflows(self):
        text = (ROOT / '.github/workflows/mac-twin-guard.yml').read_text()
        for name in ('macos.yml', 'ui-tests.yml'):
            wf = (ROOT / '.github/workflows' / name).read_text().splitlines()[0].split(': ', 1)[1]
            self.assertIn(f"'{wf}'", text)


class Review(unittest.TestCase):
    def test_draft_pr_runs_neither_cancel_nor_block(self):
        draft = lambda r: False
        self.assertEqual(guard.decide(run(1, **PR), [run(2)], never, 'macos.yml', draft)[0], [])
        self.assertEqual(guard.decide(run(2), [run(1, **PR)], never, 'macos.yml', draft)[0], [])

    def test_pr_rerun_cancels_nothing(self):
        self.assertEqual(guard.decide(run(1, attempt=2, **PR), [run(2)], never, 'macos.yml')[0], [])

    def test_ui_plain_run_yields_to_active_pr_run(self):
        ui = run(2, title='macOS UI tests manual run [plain]')
        self.assertEqual(guard.decide(ui, [run(1, **PR)], never, 'ui-tests.yml')[0], [2])

    def test_same_time_plain_twins_both_kept(self):
        a, b = run(1), run(2)
        self.assertEqual(guard.decide(a, [b], never, 'macos.yml')[0], [])
        self.assertEqual(guard.decide(b, [a], never, 'macos.yml')[0], [])

    def test_named_runner_skips_only_the_already_passed_rule(self):
        green = run(1, status='completed', conclusion='success', **PR)
        hosted = run(2, title='macOS manual run [plain] (runner hosted)')
        self.assertEqual(guard.decide(hosted, [green], never, 'macos.yml')[0], [])
        self.assertEqual(guard.decide(hosted, [run(1, **PR)], never, 'macos.yml')[0], [2])

    def test_started_run_never_cancels_itself(self):
        self.assertEqual(guard.decide(run(2), [run(1, **PR)], lambda r: True, 'macos.yml')[0], [])


class FakeHub:
    def __init__(self, runs, jobs=None, drafts=()):
        self.runs, self.jobs, self.drafts, self.cancelled = runs, jobs or {}, drafts, []

    def api(self, path):
        if path.startswith('actions/runs/'):
            return self.runs[int(path.split('/')[2])]
        sha = path.split('head_sha=')[1].split('&')[0]
        return {'workflow_runs': [r for r in self.runs.values() if r['head_sha'] == sha]}

    def started(self, r):
        return guard.GitHub.started(self, r)

    def ready(self, r):
        return r['id'] not in self.drafts

    def cancel(self, i):
        self.cancelled.append(i)


class Main(unittest.TestCase):
    def full(self, r, sha='abc1234'):
        return dict(r, name='macOS', head_sha=sha, workflow_id=7, path='.github/workflows/macos.yml')

    def test_main_cancels_decided_ids_and_writes_summary(self):
        import os, tempfile
        runs = {1: self.full(run(1, **PR)), 2: self.full(run(2)), 3: self.full(run(3), sha='other00')}
        hub = FakeHub(runs)
        hub.started = lambda r: False
        from unittest import mock
        with tempfile.NamedTemporaryFile('r') as f:
            with mock.patch.dict(os.environ, {'GITHUB_STEP_SUMMARY': f.name}):
                self.assertEqual(guard.main(['1'], hub), [2])
            self.assertIn('cancel: run 2', f.read())
        self.assertEqual(hub.cancelled, [2])

    def test_api_error_fails_open(self):
        import subprocess
        class Broken(FakeHub):
            def api(self, path):
                raise subprocess.CalledProcessError(1, 'gh', stderr='boom')
        hub = Broken({})
        self.assertEqual(guard.main(['5'], hub), [])
        self.assertEqual(hub.cancelled, [])

    def test_started_reads_only_mac_jobs(self):
        class Jobs:
            def __init__(self, jobs):
                self.jobs = jobs
            def api(self, path):
                return {'jobs': self.jobs}
        mac, linux = ['self-hosted', 'macOS'], ['ubuntu-latest']
        started = lambda jobs: guard.GitHub.started(Jobs(jobs), {'id': 1})
        self.assertFalse(started([]))
        self.assertFalse(started([dict(labels=linux, status='completed', conclusion='success'),
                                  dict(labels=mac, status='queued', conclusion=None),
                                  dict(labels=mac, status='completed', conclusion='skipped')]))
        self.assertTrue(started([dict(labels=mac, status='in_progress', conclusion=None)]))


    def test_ready_reads_the_draft_flag_once(self):
        calls = []
        class Pulls(guard.GitHub):
            def api(self, path):
                calls.append(path)
                return {'draft': path.endswith('/9')}
        hub = Pulls('o/r', True)
        self.assertFalse(hub.ready({'pull_requests': []}))
        self.assertFalse(hub.ready({'pull_requests': None}))
        self.assertTrue(hub.ready({'pull_requests': [{'number': 8}]}))
        self.assertTrue(hub.ready({'pull_requests': [{'number': 8}]}))
        self.assertFalse(hub.ready({'pull_requests': [{'number': 9}]}))
        self.assertEqual(calls, ['pulls/8', 'pulls/9'])

    def test_run_names_mark_a_named_runner_as_decide_expects(self):
        for name in ('macos.yml', 'ui-tests.yml'):
            text = (ROOT / '.github/workflows' / name).read_text()
            line = next(l for l in text.splitlines() if l.startswith('run-name:'))
            self.assertIn("format(' (runner {0})', inputs.runner)", line)


if __name__ == '__main__':
    unittest.main()
