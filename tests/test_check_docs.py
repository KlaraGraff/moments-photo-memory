import importlib.util
import io
import os
from pathlib import Path
import subprocess
from unittest import mock
import tempfile
import unittest


ROOT = Path(__file__).resolve().parent.parent
SPEC = importlib.util.spec_from_file_location("check_docs", ROOT / "scripts" / "check_docs.py")
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)

AGENTS = """# Rules

See `docs/architecture.md`, `scripts/check_x.py` and `dist/`.
For example `MomentsUITests/MomentsUITests/testFoo`.

## CI

| Workflow | What |
|---|---|
| `linux.yml` | tests |

## Other
"""

ARCHITECTURE = """# Map

<!-- directories: macos/Sources/Moments -->
| Directory | What |
|---|---|
| `macos/Sources/Moments/A` | the A screen |
<!-- end directories -->

<!-- directories: macos/MomentsCore/Sources/MomentsCore -->
| Directory | What |
|---|---|
| `macos/MomentsCore/Sources/MomentsCore/B` | B logic |
<!-- end directories -->

<!-- directories: . -->
| Directory | What |
|---|---|
| `.github` | CI |
| `docs` | docs |
| `macos` | app |
| `scripts` | checks |
<!-- end directories -->

<!-- checks: scripts/check_* -->
| Check | Stops | Runs in |
|---|---|---|
| `scripts/check_x.py` | x | `linux.yml` |
<!-- end checks -->
"""


class Fixture:
    """A small git repository shaped like this one."""

    def __init__(self, directory: str):
        self.root = Path(directory)
        self.git("init", "-q", "-b", "main")
        self.git("config", "user.email", "test@example.invalid")
        self.git("config", "user.name", "Test")
        self.write(".gitignore", "/dist/\nmacos/Config/Local.xcconfig\n")
        self.write("AGENTS.md", AGENTS)
        self.write("docs/architecture.md", ARCHITECTURE)
        self.write(".github/workflows/linux.yml", "name: Linux\n")
        self.write("scripts/check_x.py", "print('x')\n")
        self.write("macos/Sources/Moments/A/A.swift", "struct A {}\n")
        self.write("macos/MomentsCore/Sources/MomentsCore/B/B.swift", "struct B {}\n")
        self.write(
            "macos/Tests/MomentsUITests/MomentsUITests.swift",
            "final class MomentsUITests: XCTestCase {\n    func testFoo() {}\n}\n",
        )
        self.commit("start")

    def git(self, *args: str) -> str:
        return subprocess.run(
            ["git", "-c", "commit.gpgsign=false", *args],
            cwd=self.root, capture_output=True, text=True, check=True,
        ).stdout

    def write(self, name: str, text: str) -> None:
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)

    def commit(self, message: str) -> None:
        self.git("add", "-A")
        self.git("commit", "-q", "-m", message)

    def problems(self, base=None, body=""):
        return MODULE.run(MODULE.Repo(self.root), base, body)


class CheckDocsTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.repo = Fixture(self.directory.name)

    def tearDown(self):
        self.directory.cleanup()

    def messages(self, base=None, body=""):
        return [problem.message for problem in self.repo.problems(base, body)]

    def test_the_fixture_is_clean(self):
        self.assertEqual(self.messages(), [])

    def test_this_repository_is_clean(self):
        self.assertEqual([p.show() for p in MODULE.run(MODULE.Repo(ROOT))], [])

    def test_a_path_that_is_gone_is_reported_with_its_line(self):
        self.repo.write("docs/notes.md", "# Notes\n\nRun `scripts/gone.py` first.\n")
        problems = self.repo.problems()
        self.assertEqual(len(problems), 1)
        self.assertEqual((problems[0].file, problems[0].line), ("docs/notes.md", 3))
        self.assertIn("scripts/gone.py", problems[0].message)

    def test_placeholders_runtime_files_and_ignored_paths_pass(self):
        self.repo.write("docs/notes.md", (
            "# Notes\n\n`scripts/<name>.py`, `report.json`, `summary.md`, `logs/app.log`,\n"
            "`macos/Config/Local.xcconfig`, `Local.xcconfig`, `dist/`, `origin/main`,\n"
            "`https://example.com/a/b`, `tests/check-*.mjs`.\n"
        ))
        self.assertEqual(self.messages(), [])

    def test_a_bare_source_name_must_exist_somewhere(self):
        self.repo.write("docs/notes.md", "# Notes\n\n`A.swift` and `Gone.swift`.\n")
        messages = self.messages()
        self.assertEqual(len(messages), 1)
        self.assertIn("Gone.swift", messages[0])

    def test_a_path_inside_a_code_block_is_checked(self):
        self.repo.write("docs/notes.md", "# Notes\n\n```sh\npython3 scripts/gone.py --base origin/main\n```\n")
        messages = self.messages()
        self.assertEqual(len(messages), 1)
        self.assertIn("scripts/gone.py", messages[0])

    def test_a_short_folder_path_resolves_anywhere_in_the_tree(self):
        self.repo.write("docs/notes.md", "# Notes\n\n`MomentsCore/B` and `MomentsCore/Gone`.\n")
        messages = self.messages()
        self.assertEqual(len(messages), 1)
        self.assertIn("MomentsCore/Gone", messages[0])

    def test_a_renamed_test_is_reported(self):
        self.repo.write(
            "macos/Tests/MomentsUITests/MomentsUITests.swift",
            "final class MomentsUITests: XCTestCase {\n    func testBar() {}\n}\n",
        )
        messages = self.messages()
        self.assertEqual(len(messages), 1)
        self.assertIn("testFoo", messages[0])

    def test_archived_documents_are_not_checked(self):
        self.repo.write("docs/archive/old.md", "# Old\n\n`scripts/gone.py`\n")
        self.assertEqual(self.messages(), [])

    def test_the_ci_table_must_match_the_workflows(self):
        self.repo.write(".github/workflows/new.yml", "name: New\n")
        self.repo.write("AGENTS.md", AGENTS.replace("| `linux.yml` | tests |", "| `linux.yml` | tests |\n| `old.yml` | gone |"))
        messages = self.messages()
        self.assertEqual(len(messages), 2)
        self.assertTrue(any("new.yml" in m for m in messages))
        self.assertTrue(any("old.yml" in m for m in messages))

    def test_a_new_source_directory_needs_a_row_and_a_gone_one_loses_it(self):
        self.repo.write("macos/Sources/Moments/C/C.swift", "struct C {}\n")
        (self.repo.root / "macos/MomentsCore/Sources/MomentsCore/B/B.swift").unlink()
        self.repo.write("macos/MomentsCore/Sources/MomentsCore/D/D.swift", "struct D {}\n")
        messages = self.messages()
        self.assertTrue(any("macos/Sources/Moments/C" in m for m in messages))
        self.assertTrue(any("macos/MomentsCore/Sources/MomentsCore/B" in m for m in messages))
        self.assertTrue(any("macos/MomentsCore/Sources/MomentsCore/D" in m for m in messages))

    def test_a_new_check_needs_a_row(self):
        self.repo.write("scripts/check_y.py", "print('y')\n")
        messages = self.messages()
        self.assertEqual(len(messages), 1)
        self.assertIn("scripts/check_y.py", messages[0])

    def test_a_row_without_a_description_is_reported(self):
        self.repo.write("docs/architecture.md", ARCHITECTURE.replace("| the A screen |", "|  |"))
        messages = self.messages()
        self.assertEqual(len(messages), 1)
        self.assertIn("macos/Sources/Moments/A", messages[0])

    def test_changing_a_workflow_without_its_document_fails_on_a_pull_request(self):
        self.repo.git("checkout", "-q", "-b", "topic")
        self.repo.write(".github/workflows/linux.yml", "name: Linux\non: push\n")
        self.repo.commit("Run on push")
        messages = self.messages(base="main")
        self.assertEqual(len(messages), 1)
        self.assertIn("AGENTS.md", messages[0])
        self.assertIn("Docs-not-needed", messages[0])

    def test_changing_the_document_too_passes(self):
        self.repo.git("checkout", "-q", "-b", "topic")
        self.repo.write(".github/workflows/linux.yml", "name: Linux\non: push\n")
        self.repo.write("AGENTS.md", AGENTS + "\nLinux runs on push.\n")
        self.repo.commit("Run on push")
        self.assertEqual(self.messages(base="main"), [])

    def test_a_reason_in_a_commit_message_or_the_description_passes(self):
        self.repo.git("checkout", "-q", "-b", "topic")
        self.repo.write(".github/workflows/linux.yml", "name: Linux\non: push\n")
        self.repo.commit("Rename a step\n\nDocs-not-needed: only a step name changed")
        self.assertEqual(self.messages(base="main"), [])
        self.repo.git("commit", "-q", "--amend", "-m", "Rename a step")
        self.assertEqual(len(self.messages(base="main")), 1)
        self.assertEqual(self.messages(base="main", body="Fix.\n\n文档无需更新：只改了步骤名\n"), [])

    def test_an_empty_reason_does_not_pass(self):
        self.repo.git("checkout", "-q", "-b", "topic")
        self.repo.write(".github/workflows/linux.yml", "name: Linux\non: push\n")
        self.repo.commit("Rename")
        self.assertEqual(len(self.messages(base="main", body="Docs-not-needed:\n")), 1)


    def test_a_github_path_is_checked(self):
        self.repo.write("docs/notes.md", "# Notes\n\n`.github/workflows/linux.yml`, `.github/workflows/gone.yml`.\n")
        messages = self.messages()
        self.assertEqual(len(messages), 1)
        self.assertIn(".github/workflows/gone.yml", messages[0])

    def test_ordinary_words_with_a_slash_are_not_paths(self):
        self.repo.write("docs/notes.md", (
            "# Notes\n\n`actions/checkout@v4`, `actions/cache`, `Import/Export`, `Settings/General`,\n"
            "`A.swift:120:5`, `Info.plist`, `timings.txt`, `refs/pull/N/merge`, `MomentsTests/A`.\n"
        ))
        self.repo.write("macos/Tests/MomentsTests/A/ATests.swift", "final class ATests {}\n")
        self.assertEqual(self.messages(), [])

    def test_links_between_documents_are_checked(self):
        self.repo.write("docs/notes.md", (
            "# Notes\n\n[map](architecture.md), [rules](../AGENTS.md), [top](#notes),\n"
            "[web](https://example.com/x), [gone](old-plan.md).\n"
        ))
        messages = self.messages()
        self.assertEqual(len(messages), 1)
        self.assertIn("old-plan.md", messages[0])

    def test_the_top_level_table_and_a_removed_check(self):
        self.repo.write("tools/x.py", "print('x')\n")
        (self.repo.root / "scripts/check_x.py").unlink()
        self.repo.write("scripts/run.py", "print('run')\n")
        self.repo.commit("A tools folder, no check")
        messages = self.messages()
        self.assertTrue(any("`tools`" in m for m in messages))
        self.assertTrue(any("scripts/check_x.py" in m for m in messages))

    def test_an_untracked_tool_folder_needs_no_row(self):
        self.repo.write(".claude/settings.json", "{}\n")
        self.assertEqual(self.messages(), [])

    def test_a_missing_table_marker_is_reported(self):
        self.repo.write("docs/architecture.md", ARCHITECTURE.replace("<!-- checks: scripts/check_* -->", ""))
        messages = self.messages()
        self.assertTrue(any("checks: scripts/check_*" in m for m in messages))

    def test_changing_the_sharing_lab_needs_its_document(self):
        self.repo.write("docs/sharing-lab.md", "# Lab\n")
        self.repo.write("scripts/sharing_lab.py", "print('lab')\n")
        self.repo.commit("Lab")
        self.repo.git("checkout", "-q", "-b", "topic")
        self.repo.write("scripts/sharing_lab.py", "print('lab 2')\n")
        self.repo.commit("Change the lab")
        messages = self.messages(base="main")
        self.assertEqual(len(messages), 1)
        self.assertIn("docs/sharing-lab.md", messages[0])

    def test_every_coupled_path_exists_in_this_repository(self):
        repo = MODULE.Repo(ROOT)
        for rule in MODULE.COUPLINGS:
            self.assertTrue(repo.exists(rule["doc"]), rule["doc"])
            for code in rule["code"]:
                self.assertTrue(repo.exists(code), code)

    def test_the_reason_must_be_on_its_own_line_and_not_the_placeholder(self):
        self.repo.git("checkout", "-q", "-b", "topic")
        self.repo.write(".github/workflows/linux.yml", "name: Linux\non: push\n")
        self.repo.commit("Rename")
        self.assertEqual(len(self.messages(base="main", body="Docs-not-needed:\n## Verification\n")), 1)
        self.assertEqual(len(self.messages(base="main", body="Docs-not-needed: <原因>\n")), 1)
        self.assertEqual(self.messages(base="main", body="Why.\r\nDocs-not-needed: a step name only\r\nMore.\r\n"), [])

    def test_main_exit_codes_and_the_actions_format(self):
        with mock.patch("sys.stdout", new=io.StringIO()):
            self.assertEqual(MODULE.main([]), 0)
        problem = MODULE.Problem("AGENTS.md", 3, "缺了\n两行")
        with mock.patch.dict(os.environ, {"GITHUB_ACTIONS": "true"}):
            self.assertEqual(problem.show(), "::error file=AGENTS.md,line=3::缺了%0A两行")
        with mock.patch.dict(os.environ, {"GITHUB_ACTIONS": ""}):
            self.assertEqual(problem.show(), "AGENTS.md:3: 缺了\n两行")


    def test_dot_slash_short_source_paths_and_anchors_are_checked(self):
        self.repo.write("docs/notes.md", (
            "# Notes\n\n`./scripts/check_x.py`, `./scripts/gone.py`, `Sharing/Gone.swift`,\n"
            "`scripts/check_x.py#L3`, `docs/gone.md#heading`, `../scripts/check_x.py`, `../gone.py`.\n"
        ))
        messages = self.messages()
        self.assertEqual(len(messages), 4, messages)
        for gone in ("scripts/gone.py", "Sharing/Gone.swift", "docs/gone.md", "gone.py"):
            self.assertTrue(any(gone in m for m in messages), gone)

    def test_a_renamed_plist_is_caught_but_apples_generic_name_is_not(self):
        self.repo.write("macos/Config/Moments-Info.plist", "<plist/>\n")
        self.repo.write("docs/notes.md", "# Notes\n\n`Moments-Info.plist` and Apple's `Info.plist`.\n")
        self.assertEqual(self.messages(), [])
        (self.repo.root / "macos/Config/Moments-Info.plist").rename(self.repo.root / "macos/Config/App-Info.plist")
        messages = self.messages()
        self.assertEqual(len(messages), 1)
        self.assertIn("Moments-Info.plist", messages[0])

    def test_link_forms(self):
        self.repo.write("docs/my notes.md", "# Mine\n")
        self.repo.write("docs/notes.md", (
            "# Notes\n\n[a](<my notes.md>), [b](my%20notes.md), [c](../dist/report.html),\n"
            "`[not a link](gone.md)` in code.\n"
        ))
        self.assertEqual(self.messages(), [])
        self.repo.write("docs/notes.md", "# Notes\n\n[a](<old name.md>)\n")
        messages = self.messages()
        self.assertEqual(len(messages), 1)
        self.assertIn("old name.md", messages[0])

    def test_paths_outside_the_repository_are_not_claims(self):
        self.repo.write("docs/notes.md", (
            "# Notes\n\n```sh\ncd macos/MomentsCore\ncd ../..\ngit worktree add ../moments-wt\n```\n"
            "`../../elsewhere/x.py`, then `macos/Config/Local.xcconfig`.\n"
        ))
        self.assertEqual(self.messages(), [])

    def test_a_quoted_placeholder_is_not_a_reason(self):
        self.repo.git("checkout", "-q", "-b", "topic")
        self.repo.write(".github/workflows/linux.yml", "name: Linux\non: push\n")
        self.repo.commit("Rename")
        self.assertEqual(len(self.messages(base="main", body='Docs-not-needed: "<原因>"\n')), 1)

    def test_main_fails_with_problems_and_explains_a_bad_base(self):
        self.repo.write("docs/notes.md", "# Notes\n\n`scripts/gone.py`\n")
        with mock.patch.object(MODULE, "ROOT", self.repo.root), mock.patch("sys.stdout", new=io.StringIO()) as out:
            self.assertEqual(MODULE.main([]), 1)
            self.assertIn("scripts/gone.py", out.getvalue())
        with mock.patch.object(MODULE, "ROOT", self.repo.root), mock.patch("sys.stdout", new=io.StringIO()) as out:
            self.assertEqual(MODULE.main(["--base", "origin/nope"]), 2)
            self.assertIn("--base", out.getvalue())


if __name__ == "__main__":
    unittest.main()
