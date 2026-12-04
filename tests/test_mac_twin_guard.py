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


if __name__ == '__main__':
    unittest.main()
