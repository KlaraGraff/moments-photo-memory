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
HELPER_BLOCK = re.compile(r"\boutsideDelegateCallbacks\s*\{")


def _code_only(text: str) -> str:
    """Blanks `//` comments and string literals, keeping offsets and lines."""
    out = []
    i = 0
    in_string = False
    while i < len(text):
        c = text[i]
        if in_string:
            if c == "\\" and i + 1 < len(text):
                out.append("  ")
                i += 2
                continue
            if c == '"':
                in_string = False
            out.append(c if c in '"\n' else " ")
        elif text.startswith("//", i):
            end = text.find("\n", i)
            end = len(text) if end < 0 else end
            out.append(" " * (end - i))
            i = end
            continue
        else:
            if c == '"':
                in_string = True
            out.append(c)
        i += 1
    return "".join(out)


def helper_spans(code: str) -> list[tuple[int, int]]:
    """Offsets of each `outsideDelegateCallbacks { ... }` closure body."""
    spans = []
    for match in HELPER_BLOCK.finditer(code):
        depth = 0
        for index in range(match.end() - 1, len(code)):
            if code[index] == "{":
                depth += 1
            elif code[index] == "}":
                depth -= 1
                if depth == 0:
                    spans.append((match.end(), index))
                    break
    return spans


def unwrapped_calls(text: str) -> tuple[int, list[int]]:
    """(calls found, line numbers of calls outside the helper's closures)."""
    code = _code_only(text)
    spans = helper_spans(code)
    calls = list(CALL.finditer(code))
    outside = [
        code.count("\n", 0, call.start()) + 1
        for call in calls
        if not any(start <= call.start() < end for start, end in spans)
    ]
    return len(calls), outside


class SyncEngineCallTests(unittest.TestCase):
    def test_engine_calls_go_through_the_detached_helper(self):
        found = 0
        outside = []
        for path in sorted((ROOT / "macos").rglob("*.swift")):
            if "/Tests/" in str(path):
                continue
            count, lines = unwrapped_calls(path.read_text(encoding="utf-8"))
            found += count
            outside += [f"{path.relative_to(ROOT)}:{line}" for line in lines]
        self.assertGreater(found, 0, "no calls into CKSyncEngine found; did the check go stale?")
        self.assertEqual(outside, [], "await CKSyncEngine only inside CloudSyncEngine.outsideDelegateCallbacks { }")

    def test_a_call_right_after_the_helper_block_is_caught(self):
        text = (
            "try await outsideDelegateCallbacks {\n"
            "    try await engine.fetchChanges()\n"
            "}\n"
            "try await engine.sendChanges()\n"
        )
        self.assertEqual(unwrapped_calls(text), (2, [4]))

    def test_a_long_helper_block_passes(self):
        body = "".join(f'    log("step {n} {{")\n' for n in range(8))
        text = f"try await outsideDelegateCallbacks {{\n{body}    try await engine.sendChanges()\n}}\n"
        self.assertEqual(unwrapped_calls(text), (1, []))

    def test_a_comment_naming_the_helper_does_not_count(self):
        text = "// see outsideDelegateCallbacks {\ntry await engine.fetchChanges()\n"
        self.assertEqual(unwrapped_calls(text), (1, [2]))

    def test_calls_in_comments_are_ignored(self):
        self.assertEqual(unwrapped_calls("// engine.fetchChanges() runs later\n"), (0, []))


if __name__ == "__main__":
    unittest.main()
