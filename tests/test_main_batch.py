from pathlib import Path
import importlib.util
import re
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('main_batch_gate', ROOT / 'scripts' / 'main_batch_gate.py')
gate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gate)


class GateDecision(unittest.TestCase):
    def test_three_app_merges_start_a_batch(self):
        self.assertFalse(gate.is_due(2, 0.5))
        self.assertTrue(gate.is_due(3, 0.0))

    def test_a_single_merge_waits_at_most_three_hours(self):
        self.assertFalse(gate.is_due(1, 2.9))
        self.assertTrue(gate.is_due(1, 3.0))

    def test_nothing_waiting_never_starts_unless_forced(self):
        self.assertFalse(gate.is_due(0, 10.0))
        self.assertTrue(gate.is_due(0, 0.0, force=True))

    def test_docs_only_merges_do_not_count(self):
        self.assertFalse(gate.touches_app(['AGENTS.md', 'docs/notes.txt', 'macos/README.md']))
        self.assertTrue(gate.touches_app(['AGENTS.md', 'macos/Sources/Moments/Models.swift']))
        self.assertTrue(gate.touches_app(['.github/workflows/macos.yml']))


class HighRiskPullRequests(unittest.TestCase):
    """The UI-test chooser runs the whole suite on high-risk pull requests."""

    @classmethod
    def setUpClass(cls):
        text = (ROOT / '.github/workflows/ui-tests.yml').read_text()
        match = re.search(r"if \[ \"\$mode\" = core \] && printf '%s\\n' \"\$changed\" \| grep -Eq '([^']+)'", text)
        assert match, 'high-risk pattern not found in ui-tests.yml'
        cls.pattern = match.group(1)

    def full(self, path):
        return subprocess.run(['grep', '-Eq', self.pattern], input=path + '\n', text=True).returncode == 0

    def test_high_risk_paths_run_the_whole_suite(self):
        for path in ['macos/Sources/Moments/Models.swift',
                     'macos/Sources/Moments/SchemaV10Frozen.swift',
                     'macos/Sources/Moments/AppIdentityMigration.swift',
                     'macos/Sources/Moments/Sharing/SyncModelCoding.swift',
                     'macos/Sources/Moments/Backup/LibraryBackup.swift',
                     'macos/MomentsCore/Sources/MomentsCore/Sync/SyncSchema.swift',
                     'macos/MomentsCore/Sources/MomentsCore/Backup/BackupPolicy.swift',
                     'macos/Config/CloudKitSchema.ckdb',
                     'macos/Config/Moments.entitlements',
                     'scripts/release_mac.sh']:
            with self.subTest(path=path):
                self.assertTrue(self.full(path))

    def test_ordinary_paths_keep_the_core_list(self):
        for path in ['macos/Sources/Moments/Library/LibraryModel.swift',
                     'macos/Sources/Moments/Sharing/ShareView.swift',
                     'macos/Sources/Moments/Chapters/ChaptersView.swift',
                     'macos/MomentsCore/Sources/MomentsCore/Trips/TripRules.swift']:
            with self.subTest(path=path):
                self.assertFalse(self.full(path))


if __name__ == '__main__':
    unittest.main()
