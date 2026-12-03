"""The PageProbe CI helpers: the report summary and the stall watchdog."""
from pathlib import Path
import json
import importlib.util
import subprocess
import sys
import tempfile
import textwrap
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]


def module(name):
    spec = importlib.util.spec_from_file_location(name, ROOT / 'scripts' / f'{name}.py')
    value = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(value)
    return value


summary = module('page_probe_summary')
watchdog = module('page_probe_watchdog')

# Lines as a CI job log shows them (synthetic library, CI Mac).
BEFORE = textwrap.dedent("""\
    2026-10-31T19:21:02.6520330Z page probe: 3 cores
    2026-10-31T19:21:02.6520700Z imported 5000 (trips 41, places 2218) in 10.7 s; faces 3226, day notes 46, photo notes 52, chapters 8 in 1.9 s
    2026-10-31T19:21:02.6556360Z page report (after import (faces, bursts, place names)): selection-to-shell not observed, first-content 1.67 s, first-thumbnail not observed, fully-settled 176.02 s, cancellation-observed no, longest stall 4227 ms, stalls>100ms 67, main busy 138.47 s, memory 201 MB (-13)
    2026-10-31T19:21:02.6597710Z page report (People): selection-to-shell 1.25 s, first-content 1.30 s, first-thumbnail 1.46 s, fully-settled 44.89 s (timed out), cancellation-observed no, longest stall 1458 ms, stalls>100ms 131, main busy 43.78 s, memory 188 MB (-13)
    main thread samples: 12000 (every 2.0 ms)
    2026-10-31T19:21:02.6755520Z page report (Library): selection-to-shell 1.19 s, first-content 1.37 s, first-thumbnail 2.12 s, fully-settled 2.12 s, cancellation-observed no, longest stall 2119 ms, stalls>100ms 1, main busy 2.14 s, memory 263 MB (+13)
    """)
AFTER = textwrap.dedent("""\
    page report (People): selection-to-shell 0.20 s, first-content 0.40 s, first-thumbnail 0.50 s, fully-settled 3.10 s, cancellation-observed no, longest stall 310 ms, stalls>100ms 4, main busy 2.00 s, memory 180 MB (+1)
    page report (Library): selection-to-shell 1.19 s, first-content 1.37 s, first-thumbnail 2.12 s, fully-settled 2.12 s, cancellation-observed no, longest stall 2119 ms, stalls>100ms 1, main busy 2.14 s, memory 263 MB (+13)
    page report (Map): selection-to-shell 0.77 s, first-content 2.19 s, first-thumbnail not observed, fully-settled 3.91 s, cancellation-observed no, longest stall 2192 ms, stalls>100ms 2, main busy 3.91 s, memory 299 MB (+111)
    """)



def run_report(after_content, after_settled, after_longest, after_stalls, after_busy, apply_longest, with_prepare=True):
    """One synthetic probe report in the current format (made-up numbers)."""
    prepare = 'tally (after import (faces, bursts, place names)): search: prepare x12, 900 ms, longest 166 ms\n' if with_prepare else ''
    return (
        'page probe: 18 cores, 50000 synthetic photos\n'
        'main thread id: 259 (0x103)\n'
        f'page report (after import (faces, bursts, place names)): selection-to-shell not observed, first-content {after_content:.2f} s, '
        f'first-thumbnail 4.71 s, fully-settled {after_settled:.2f} s, cancellation-observed no, longest stall {after_longest} ms, '
        f'stalls>100ms {after_stalls}, main busy {after_busy:.2f} s, memory 725 MB (-91), worst stretch with screen commit {after_longest + 6} ms\n'
        f'tally (after import (faces, bursts, place names)): store: apply x34, 2210 ms, longest {apply_longest} ms\n'
        + prepare +
        'tally (after import (faces, bursts, place names)): photos with moved layout x1321, 0 ms\n'
        'long stalls (the 2 longest over 100 ms; named main-thread jobs inside each, a job inside another counted in both):\n'
        f'  #1 {after_longest} ms (with screen commit {after_longest + 6} ms), 41.20 s into the phase: store: apply 222 ms, search: prepare 166 ms\n'
        '  #2 300 ms (with screen commit 305 ms), 12.00 s into the phase: no named job\n'
        'main thread samples: 1886 (every 4.0 ms; measured 4.6 ms; only stretches of 100 ms or more kept)\n'
        'page report (Chapters): selection-to-shell 0.15 s, first-content 0.20 s, first-thumbnail not observed, fully-settled 0.35 s, '
        'cancellation-observed no, longest stall 355 ms, stalls>100ms 1, main busy 0.41 s, memory 736 MB (+11), worst stretch with screen commit 371 ms\n'
        'tally (Chapters): chapters: input key x3, 140 ms, longest 131 ms\n'
        'long stalls (the 1 longest over 100 ms; named main-thread jobs inside each, a job inside another counted in both):\n'
        '  #1 355 ms (with screen commit 371 ms), 0.02 s into the phase: chapters: input key 131 ms\n'
    )


RUN_ONE = run_report(2.23, 97.64, 554, 51, 25.99, 222)
RUN_TWO = run_report(2.10, 90.00, 466, 41, 21.90, 180, with_prepare=False)
RUN_THREE = run_report(2.40, 99.00, 500, 46, 24.00, 240, with_prepare=False)


class SummaryTests(unittest.TestCase):
    def test_parses_phases_with_parentheses_timeouts_and_missing_values(self):
        rows, notes = summary.parse(BEFORE)
        self.assertEqual([row['phase'] for row in rows], ['after import (faces, bursts, place names)', 'People', 'Library'])
        people = rows[1]
        self.assertTrue(people['timed_out'])
        self.assertEqual(people['settled'], 44.89)
        self.assertEqual((people['stalls'], people['longest'], people['busy']), (131, 1458, 43.78))
        self.assertIsNone(rows[0]['shell'])
        self.assertFalse(rows[2]['timed_out'])
        self.assertTrue(notes[0].startswith('imported 5000'))

    def test_summary_names_the_pages_that_timed_out(self):
        text = summary.summary(BEFORE)
        self.assertIn('44.89 s (timed out)', text)
        self.assertIn('timed out (never settled within the phase limit): People', text)
        markdown = summary.summary(BEFORE, markdown=True)
        self.assertIn('| People | 1.25 s | 1.30 s | 44.89 s (timed out) | 1458 ms | 131 | 43.78 s | 188 MB |', markdown)

    def test_compare_shows_before_and_after_per_phase(self):
        text = summary.compare(BEFORE, AFTER, markdown=True)
        self.assertIn('| People | 1.30 s → 0.40 s | 44.89 s (timed out) → 3.10 s | 1458 ms → 310 ms | 131 → 4 | 43.78 s → 2.00 s |', text)
        # Phases only one side has are kept, with a dash for the other side.
        self.assertIn('| Map | – | – | – | – | – |', text)
        self.assertIn('after import (faces, bursts, place names)', text)

    def test_empty_input_says_so(self):
        self.assertEqual(summary.summary('nothing here'), 'no page report lines found')

    def test_a_report_line_with_the_commit_length_still_parses(self):
        rows, _ = summary.parse(RUN_ONE)
        self.assertEqual(rows[0]['longest'], 554)
        self.assertEqual(rows[0]['memory'], 725)

    def test_tallies_and_long_stalls_are_read_per_phase(self):
        tallies, stalls = summary.parse_details(RUN_ONE)
        after = tallies['after import (faces, bursts, place names)']
        self.assertEqual(after['store: apply'], (34, 2210, 222))
        # A plain count has no longest.
        self.assertEqual(after['photos with moved layout'], (1321, 0, None))
        self.assertEqual(stalls['after import (faces, bursts, place names)'][0],
                         (554, 560, 'store: apply 222 ms, search: prepare 166 ms'))
        self.assertEqual(stalls['Chapters'], [(355, 371, 'chapters: input key 131 ms')])

    def test_a_stall_that_began_before_its_phase_is_read_too(self):
        # A stretch already running when the phase began starts before it.
        report_line = next(line for line in RUN_ONE.split('\n') if line.startswith('page report ('))
        text = (report_line + '\n'
                '  #1 1321 ms (with screen commit 1321 ms), -0.27 s into the phase: photo facts: read slice 3 ms\n')
        _, stalls = summary.parse_details(text)
        self.assertEqual(list(stalls.values())[0], [(1321, 1321, 'photo facts: read slice 3 ms')])

    def test_a_comparison_across_store_kinds_says_so(self):
        on_disk = RUN_ONE.replace('page probe: 18 cores, 50000 synthetic photos', 'page probe: 18 cores, 50000 synthetic photos, store on disk')
        self.assertIn('page probe: 18 cores', RUN_ONE)
        warned = summary.compare_runs([RUN_ONE], [on_disk])
        self.assertIn('warning: the store differs (before: in memory; after: on disk)', warned)
        self.assertNotIn('warning', summary.compare_runs([on_disk], [on_disk]))
        self.assertIn('warning: the store differs', summary.compare(RUN_ONE, on_disk))

    def test_runs_give_the_median_and_the_range(self):
        text = summary.runs([RUN_ONE, RUN_TWO, RUN_THREE], markdown=True)
        self.assertIn('| after import (faces, bursts, place names) | 3 | 2.23 s (2.10–2.40) | 97.64 s (90.00–99.00) | 500 ms (466–554) | 46 (41–51) | 24.00 s (21.90–25.99) |', text)
        self.assertIn('| store: apply | 222 ms (180–240) |', text)
        # A job only some runs had: the median of those.
        self.assertIn('| search: prepare | 166 ms |', text)

    def test_runs_before_and_after_compare_the_medians(self):
        text = summary.compare_runs([RUN_ONE, RUN_TWO], [RUN_THREE], markdown=True)
        self.assertIn('| Chapters | 2 → 1 | 0.20 s (0.20–0.20) → 0.20 s | 355 ms (355–355) → 355 ms | 1 → 1 |', text)
        self.assertIn('| store: apply | 201 ms (180–222) → 240 ms |', text)

    def test_command_line_runs_and_before_after(self):
        with tempfile.TemporaryDirectory() as folder:
            names = []
            for index, text in enumerate([RUN_ONE, RUN_TWO, RUN_THREE]):
                path = Path(folder) / f'run-{index}.txt'
                path.write_text(text)
                names.append(str(path))
            out = subprocess.run([sys.executable, str(ROOT / 'scripts' / 'page_probe_summary.py'), '--runs', *names],
                                 capture_output=True, text=True, check=True).stdout
            self.assertIn('jobs in "after import (faces, bursts, place names)"', out)
            out = subprocess.run([sys.executable, str(ROOT / 'scripts' / 'page_probe_summary.py'),
                                  '--before', names[0], names[1], '--after', names[2]],
                                 capture_output=True, text=True, check=True).stdout
            self.assertIn('2 → 1', out)


def heartbeat(beat, phases_done=0, main_silent=0.0, phase='People'):
    return (f'beat={beat}\tuptime=10.0\tphases_done={phases_done}\tphase_elapsed=2.0\tmain_silent={main_silent}'
            f'\tmemory_mb=200\tlast_finished=none\tdetail=waiting for a quiet main thread\tphase={phase}\n')


class FakeClock:
    def __init__(self):
        self.now = 1000.0

    def __call__(self):
        return self.now


class WatchdogCheckTests(unittest.TestCase):
    def make(self, folder, clock, **limits):
        options = dict(launch_grace=60, stale_heartbeat=30, main_silent=40, no_progress=100)
        options.update(limits)
        return watchdog.Watchdog(folder, Path(folder) / 'diag', print_every=60, poll=1, app_name='Moments',
                                 clock=clock, **options)

    def test_heartbeat_fields_keep_spaces_in_the_phase_name(self):
        fields = watchdog.parse_heartbeat(heartbeat(3, phase='after import (faces, bursts, place names)'))
        self.assertEqual(fields['phase'], 'after import (faces, bursts, place names)')
        self.assertEqual(fields['detail'], 'waiting for a quiet main thread')

    def test_no_heartbeat_is_fine_until_the_launch_grace_runs_out(self):
        with tempfile.TemporaryDirectory() as folder:
            clock = FakeClock()
            dog = self.make(folder, clock)
            clock.now += 59
            self.assertIsNone(dog.check())
            clock.now += 2
            self.assertIn('never started the page probe', dog.check())

    def test_a_heartbeat_that_stops_changing_is_stuck(self):
        with tempfile.TemporaryDirectory() as folder:
            clock = FakeClock()
            dog = self.make(folder, clock)
            path = Path(folder) / 'page-heartbeat.txt'
            path.write_text(heartbeat(1))
            self.assertIsNone(dog.check())
            clock.now += 20
            path.write_text(heartbeat(2))
            self.assertIsNone(dog.check())
            clock.now += 31
            self.assertIn('heartbeat stopped', dog.check())

    def test_an_unanswered_main_thread_is_stuck(self):
        with tempfile.TemporaryDirectory() as folder:
            clock = FakeClock()
            dog = self.make(folder, clock)
            path = Path(folder) / 'page-heartbeat.txt'
            path.write_text(heartbeat(1, main_silent=12.0, phase='Map'))
            self.assertIsNone(dog.check())
            path.write_text(heartbeat(2, main_silent=41.0, phase='Map'))
            self.assertIn('main thread left a ping unanswered for 41 s during "Map"', dog.check())

    def test_finished_phases_count_as_progress(self):
        with tempfile.TemporaryDirectory() as folder:
            clock = FakeClock()
            dog = self.make(folder, clock)
            path = Path(folder) / 'page-heartbeat.txt'
            for beat in range(1, 5):
                path.write_text(heartbeat(beat, phases_done=beat))
                self.assertIsNone(dog.check())
                clock.now += 25
            # Still beating, but stuck in one phase for longer than allowed.
            for beat in range(5, 11):
                path.write_text(heartbeat(beat, phases_done=4))
                clock.now += 25
                reason = dog.check()
            self.assertIn('no phase finished', reason)

    def test_a_later_launch_counting_from_zero_still_makes_progress(self):
        with tempfile.TemporaryDirectory() as folder:
            clock = FakeClock()
            # Each phase stays under the limit; the launch as a whole does not.
            dog = self.make(folder, clock, no_progress=600)
            path = Path(folder) / 'page-heartbeat.txt'
            (Path(folder) / 'page-report.txt').write_text('page report (Library): x\n' * 30)
            path.write_text(heartbeat(1, phases_done=30, phase='memory by part'))
            self.assertIsNone(dog.check())
            # The folder import launch begins at 0 phases and writes its own report.
            for beat in range(2, 40):
                clock.now += 25
                phase = 'folder import' if beat < 20 else 'faces and bursts after folder import'
                if beat == 20:
                    (Path(folder) / 'import-report.txt').write_text('page report (folder import): x\n')
                path.write_text(heartbeat(beat, phases_done=1 if beat >= 20 else 0, phase=phase))
                self.assertIsNone(dog.check(), beat)


SAMPLE = """Analysis of sampling Moments (pid 1) every 1 millisecond
Call graph:
    812 Thread_1   DispatchQueue_1: com.apple.main-thread  (serial)
    + 812 start  (in dyld) + 6992  [0x18b5ac4e4]
    +   812 NSApplicationMain  (in AppKit) + 880  [0x18fe357b0]
    +     800 md::MapEngine::renderSceneSync(double)  (in VectorKit) + 40  [0x1]
    +     ! 800 _dispatch_async_and_wait_f  (in libdispatch.dylib) + 12  [0x2]
    +     ! : 800 _dispatch_kq_poll  (in libdispatch.dylib) + 8  [0x3]
    +     12 CFRunLoopRun  (in CoreFoundation) + 1  [0x4]
    812 Thread_2   DispatchQueue_77: com.apple.geo.TaskQueue  (serial)
    + 812 _dispatch_worker_thread2  (in libdispatch.dylib) + 1  [0x5]
    +   812 geo::TaskQueue::run()  (in VectorKit) + 1  [0x6]
    +     700 md::LabelManager::layout()  (in VectorKit) + 1  [0x7]  Labels.cpp:12
    +     112 md::Other()  (in VectorKit) + 1  [0x8]

Total number in stack (recursive counted multiple times):
Sort by top of stack, same collapsed (when >= 5):
        _dispatch_kq_poll  (in libdispatch.dylib)        800
        md::LabelManager::layout()  (in VectorKit)        700
"""


class SampleDigestTests(unittest.TestCase):
    def test_each_thread_keeps_its_heaviest_branch_only(self):
        digest = watchdog.sample_digest(SAMPLE)
        lines = digest.splitlines()
        self.assertIn('812 Thread_1   DispatchQueue_1: com.apple.main-thread  (serial)', lines)
        self.assertIn('     800 _dispatch_kq_poll  (in libdispatch.dylib)', lines)
        self.assertNotIn('CFRunLoopRun', digest)
        self.assertIn('     700 md::LabelManager::layout()  (in VectorKit)', lines)
        self.assertNotIn('md::Other', digest)
        self.assertIn('Sort by top of stack, same collapsed (when >= 5):', digest)

    def test_without_a_call_graph_it_says_so(self):
        self.assertEqual(watchdog.sample_digest('nothing'), 'no call graph in the sample')


class WatchdogRunTests(unittest.TestCase):
    def run_watchdog(self, folder, child, *limits):
        args = ['--page-dir', folder, '--diagnostics', str(Path(folder) / 'diag'), '--poll', '0.1',
                '--print-every', '0.5', '--stop-grace', '2', '--app-name', 'MomentsTestNoSuchApp', *limits,
                '--', sys.executable, '-c', child]
        return subprocess.run([sys.executable, str(ROOT / 'scripts' / 'page_probe_watchdog.py'), *args],
                              capture_output=True, text=True, timeout=60)

    def test_a_finished_command_keeps_its_exit_code(self):
        with tempfile.TemporaryDirectory() as folder:
            result = self.run_watchdog(folder, 'import sys; sys.exit(3)')
            self.assertEqual(result.returncode, 3, result.stdout + result.stderr)
            self.assertFalse((Path(folder) / 'diag').exists())

    def test_a_command_killed_by_a_signal_exits_like_a_shell_reports_it(self):
        with tempfile.TemporaryDirectory() as folder:
            result = self.run_watchdog(folder, 'import os, signal; os.kill(os.getpid(), signal.SIGTERM)')
            self.assertEqual(result.returncode, 128 + 15, result.stdout + result.stderr)

    def test_a_stuck_probe_is_ended_with_diagnostics(self):
        with tempfile.TemporaryDirectory() as folder:
            # The child plays an app whose main thread stopped answering.
            child = textwrap.dedent(f"""
                import pathlib, time
                folder = pathlib.Path({folder!r})
                (folder / 'page-report.txt').write_text('page probe: 3 cores\\n')
                (folder / 'page-stuck-main.txt').write_text('main thread stack 1 (3 frames):\\n  Moments.MapScreen.body.getter\\n')
                beat = 0
                while True:
                    beat += 1
                    (folder / 'page-heartbeat.txt').write_text(
                        f'beat={{beat}}\\tphases_done=3\\tphase_elapsed=9\\tmain_silent={{beat * 5}}\\tphase=Map\\n')
                    time.sleep(0.1)
                """)
            started = time.monotonic()
            result = self.run_watchdog(folder, child, '--main-silent', '20')
            self.assertEqual(result.returncode, watchdog.STUCK_EXIT, result.stdout + result.stderr)
            self.assertLess(time.monotonic() - started, 30)
            self.assertIn('PROBE-WATCHDOG-BEGIN', result.stdout)
            self.assertIn('Moments.MapScreen.body.getter', result.stdout)
            self.assertIn('main thread left a ping unanswered', result.stdout)
            diag = Path(folder) / 'diag'
            self.assertTrue((diag / 'WATCHDOG.txt').exists())
            self.assertTrue((diag / 'pages' / 'page-stuck-main.txt').exists())
            self.assertTrue((diag / 'processes.txt').exists())

    def test_status_lines_reach_the_log_while_waiting(self):
        with tempfile.TemporaryDirectory() as folder:
            result = self.run_watchdog(folder, 'import time; time.sleep(1.2)')
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn('waiting for the app to start the probe', result.stdout)




class CrashDigestTests(unittest.TestCase):
    def test_a_crash_report_gives_its_reason_and_crashed_thread(self):
        body = {
            'exception': {'type': 'EXC_BREAKPOINT', 'signal': 'SIGTRAP'},
            'termination': {'namespace': 'SIGNAL', 'indicator': 'Trace/BPT trap: 5'},
            'asi': {'libswiftCore.dylib': ['Fatal error: synthetic']},
            'usedImages': [{'name': 'Moments'}, {'name': 'libswiftCore.dylib'}],
            'threads': [
                {'id': 1, 'frames': [{'imageIndex': 0, 'symbol': 'idle'}]},
                {'id': 2, 'triggered': True, 'queue': 'com.apple.root.default-qos',
                 'frames': [{'imageIndex': 1, 'symbol': '_assertionFailure'},
                            {'imageIndex': 0, 'symbol': 'PageProbeSync.pass()', 'sourceFile': 'PageProbeSync.swift', 'sourceLine': 70}]},
            ],
        }
        text = json.dumps({'app_name': 'Moments'}) + '\n' + json.dumps(body)
        digest = watchdog.crash_digest(text)
        self.assertIn('exception: EXC_BREAKPOINT, SIGTRAP', digest)
        self.assertIn('termination: SIGNAL Trace/BPT trap: 5', digest)
        self.assertIn('libswiftCore.dylib: Fatal error: synthetic', digest)
        self.assertIn('crashed thread: com.apple.root.default-qos', digest)
        self.assertIn('Moments  PageProbeSync.pass() PageProbeSync.swift:70', digest)
        self.assertNotIn('idle', digest)

    def test_text_that_is_not_json_is_shown_as_it_is(self):
        self.assertEqual(watchdog.crash_digest('first\nnot json'), 'first\nnot json')


if __name__ == '__main__':
    unittest.main()
