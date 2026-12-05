"""Every awaited call into CKSyncEngine runs outside its delegate callbacks.

Since macOS 27 the engine traps when a task descended from one of its
delegate callbacks awaits `fetchChanges` or `sendChanges` ("Try a detached
Task instead"). CloudSyncEngine.outsideDelegateCallbacks runs them in a
detached task; this check keeps new calls from going around it.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CALL = re.compile(r"\.(fetchChanges|sendChanges|cancelOperations)\(")


class SyncEngineCallTests(unittest.TestCase):
    def test_engine_calls_go_through_the_detached_helper(self):
        found = 0
        outside = []
        for path in sorted((ROOT / "macos").rglob("*.swift")):
            if "/Tests/" in str(path):
                continue
            lines = path.read_text(encoding="utf-8").splitlines()
            for number, line in enumerate(lines):
                if line.strip().startswith("//") or not CALL.search(line):
                    continue
                found += 1
                before = "\n".join(lines[max(0, number - 4):number])
                if "outsideDelegateCallbacks" not in before:
                    outside.append(f"{path.relative_to(ROOT)}:{number + 1}: {line.strip()}")
        self.assertGreater(found, 0, "no calls into CKSyncEngine found; did the check go stale?")
        self.assertEqual(outside, [], "await CKSyncEngine only inside CloudSyncEngine.outsideDelegateCallbacks")


if __name__ == "__main__":
    unittest.main()
