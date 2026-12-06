"""Tests for scripts/ui_screen_watch.py: when a silent screen stops the run."""
import importlib.util, unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('ui_screen_watch', ROOT / 'scripts' / 'ui_screen_watch.py')
watch = importlib.util.module_from_spec(spec)
spec.loader.exec_module(watch)

T = "error: -[X testA] : Failed to get matching snapshots: Timed out while evaluating UI query.\\n"
P = "Test Case '-[X testB]' passed (3.1 seconds).\\n"


class Silent(unittest.TestCase):
    def test_two_timeouts_before_any_pass(self):
        self.assertTrue(watch.silent(T + T))

    def test_one_timeout_is_a_test_failure_not_a_silent_screen(self):
        self.assertFalse(watch.silent(T))
        self.assertFalse(watch.silent(T + P + T))

    def test_timeouts_after_a_pass_do_not_count(self):
        self.assertFalse(watch.silent(P + T + T + T))


if __name__ == '__main__':
    unittest.main()
