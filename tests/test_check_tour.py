"""Tests of the release tour check (scripts/check_tour.py): Mac and iPhone
surfaces need a stop in their own app's tour, and the Other-app line."""
import contextlib
import io
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'scripts'))

import check_tour  # noqa: E402

MAC_PAGE = check_tour.APP + 'Library/Screen.swift'
PHONE_PAGE = check_tour.PHONE + 'Chapters/ChaptersList.swift'
PHONE_TOUR = check_tour.PHONE_TOURS + 'ChaptersTourUITests.swift'


class Fixture:
    def __init__(self, directory):
        self.root = Path(directory)
        self.git('init', '-q', '-b', 'main')
        self.git('config', 'user.email', 'test@example.invalid')
        self.git('config', 'user.name', 'Test')
        self.write(check_tour.TOUR, 'func testTour() {\n    begin("01", "x")\n}\n')
        self.write(MAC_PAGE, 'struct Screen: View {}\n')
        self.write(PHONE_PAGE, 'struct ChaptersList: View {}\n')
        self.commit('start')
        self.git('checkout', '-q', '-b', 'work')

    def write(self, path, text):
        target = self.root / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(text, encoding='utf-8')

    def git(self, *args):
        subprocess.run(['git', *args], cwd=self.root, check=True, capture_output=True)

    def commit(self, message):
        self.git('add', '-A')
        self.git('-c', 'commit.gpgsign=false', 'commit', '-q', '-m', message)

    def check(self, body='', one_release=False):
        out = io.StringIO()
        with contextlib.redirect_stdout(out), mock.patch.dict(os.environ, {'GITHUB_ACTIONS': ''}):
            problems = check_tour.check_branch('main', body, self.root, one_release)
        return problems, out.getvalue()


class TourTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.fixture = Fixture(self.directory.name)

    def tearDown(self):
        self.directory.cleanup()

    def add_phone_sheet(self):
        self.fixture.write(PHONE_PAGE, 'struct ChaptersList: View {\n    var body: some View { x.sheet(isPresented: $a) { } }\n}\n')

    def test_an_iphone_sheet_needs_an_iphone_tour_stop(self):
        self.add_phone_sheet()
        self.fixture.commit('a sheet')
        problems, _ = self.fixture.check()
        self.assertEqual(len(problems), 1)
        self.assertIn('MomentsPhoneUITests', problems[0])

    def test_the_mac_tour_does_not_count_for_the_iphone(self):
        self.add_phone_sheet()
        self.fixture.write(check_tour.TOUR, 'func testTour() {\n    begin("01", "x")\n    shot("01", "y")\n}\n')
        self.fixture.commit('a sheet, the wrong tour')
        self.assertEqual(len(self.fixture.check()[0]), 1)

    def test_an_iphone_tour_file_lets_it_through(self):
        self.add_phone_sheet()
        self.fixture.write(PHONE_TOUR, 'func testTour() {}\n')
        self.fixture.commit('a sheet and its stop')
        self.assertEqual(self.fixture.check()[0], [])

    def test_another_pages_tour_does_not_count(self):
        self.add_phone_sheet()
        self.fixture.write(check_tour.PHONE_TOURS + 'RecentTourUITests.swift', 'func testTour() {}\n')
        self.fixture.commit('a sheet, the wrong page tour')
        problems, _ = self.fixture.check()
        self.assertEqual(len(problems), 1)
        self.assertIn('ChaptersTourUITests.swift', problems[0])

    def test_a_shared_tour_file_named_like_a_page_is_not_that_pages(self):
        self.fixture.write(check_tour.PHONE + 'Moments/MomentsPage.swift', 'struct MomentsPage: View {}\n')
        self.fixture.commit('a page')
        self.fixture.write(check_tour.PHONE + 'Moments/MomentsPage.swift', 'struct MomentsPage: View { var body: some View { x.sheet(item: $i) { _ in } } }\n')
        self.fixture.write(check_tour.PHONE_TOURS + 'MomentsPhoneTourSupport.swift', 'func shot() {}\n')
        self.fixture.commit('a sheet, the framework file')
        problems = self.fixture.check()[0]
        self.assertEqual(len(problems), 2)  # the page and its sheet
        self.assertTrue(all('MomentsTourUITests.swift' in p for p in problems))

    def test_app_and_design_surfaces_take_any_iphone_tour(self):
        self.fixture.write(check_tour.PHONE + 'App/Tabs.swift', 'struct Tabs: View { var body: some View { x.sheet(item: $i) { _ in } } }\n')
        self.fixture.write(check_tour.PHONE_TOURS + 'RecentTourUITests.swift', 'func testTour() {}\n')
        self.fixture.commit('an app sheet')
        self.assertEqual(self.fixture.check()[0], [])

    def test_an_iphone_push_counts_but_not_on_the_mac(self):
        self.fixture.write(PHONE_PAGE, 'struct ChaptersList: View { var body: some View { x.navigationDestination(for: T.self) { _ in } } }\n')
        self.fixture.write(MAC_PAGE, 'struct Screen: View { var body: some View { x.navigationDestination(for: T.self) { _ in } } }\n')
        self.fixture.commit('pushes')
        problems, _ = self.fixture.check()
        self.assertEqual(len(problems), 1)
        self.assertIn('navigationDestination', problems[0])

    def test_iphone_tour_groups_are_unique_across_files(self):
        self.fixture.write(check_tour.PHONE_TOURS + 'ChaptersTourUITests.swift', 'begin("01", "a")\nbegin("02", "b")\n')
        self.fixture.write(check_tour.PHONE_TOURS + 'RecentTourUITests.swift', 'begin("02", "c")\nbegin("03", "d")\nbegin("03", "e")\n')
        self.fixture.commit('two tours')
        with mock.patch.dict(os.environ, {'GITHUB_ACTIONS': ''}):
            problems = check_tour.phone_tour_groups(self.fixture.root)
        self.assertEqual(len(problems), 2, problems)
        self.assertTrue(any('组号 02' in p and 'ChaptersTourUITests' in p for p in problems))

    def test_the_command_line_reads_the_pr_body(self):
        self.add_phone_sheet()
        self.fixture.commit('a sheet')
        out = io.StringIO()
        with mock.patch.object(check_tour, 'ROOT', self.fixture.root), contextlib.redirect_stdout(out), \
                mock.patch.dict(os.environ, {'GITHUB_ACTIONS': '', 'PR_BODY': ''}):
            self.assertEqual(check_tour.main(['--base', 'main']), 1)
        with mock.patch.object(check_tour, 'ROOT', self.fixture.root), contextlib.redirect_stdout(out), \
                mock.patch.dict(os.environ, {'GITHUB_ACTIONS': '', 'PR_BODY': 'Tour-not-needed: same sheet\n'}):
            self.assertEqual(check_tour.main(['--base', 'main']), 0)

    def test_a_file_without_tour_in_its_name_is_not_a_tour(self):
        self.add_phone_sheet()
        self.fixture.write(check_tour.PHONE_TOURS + 'ChaptersUITests.swift', 'func testX() {}\n')
        self.fixture.commit('a sheet and a plain test')
        self.assertEqual(len(self.fixture.check()[0]), 1)

    def test_a_new_page_and_full_screen_cover_count(self):
        self.fixture.write(check_tour.PHONE + 'Recent/RecentPage.swift',
                           'struct RecentPage: View {\n    var body: some View { x.fullScreenCover(item: $i) { _ in } }\n}\n')
        self.fixture.commit('a page')
        problems, _ = self.fixture.check()
        self.assertEqual(len(problems), 2)

    def test_a_mac_sheet_still_needs_the_mac_tour(self):
        self.fixture.write(MAC_PAGE, 'struct Screen: View {\n    var body: some View { x.alert("a", isPresented: $b) { } }\n}\n')
        self.fixture.write(PHONE_TOUR, 'func testTour() {}\n')
        self.fixture.commit('an alert, the wrong tour')
        problems, _ = self.fixture.check()
        self.assertEqual(len(problems), 1)
        self.assertIn(check_tour.TOUR, problems[0])

    def test_tour_not_needed_lets_it_through(self):
        self.add_phone_sheet()
        self.fixture.commit('a sheet')
        problems, out = self.fixture.check('Tour-not-needed: replaces the old sheet\n')
        self.assertEqual(problems, [])
        self.assertIn('放行', out)


class OtherAppTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.fixture = Fixture(self.directory.name)
        self.fixture.write(MAC_PAGE, 'struct Screen: View {\n    var body: some View { Menu("a") { } }\n}\n')
        self.fixture.write(check_tour.TOUR, 'func testTour() {\n    begin("01", "x")\n    shot("01", "y")\n}\n')
        self.fixture.commit('a menu with its stop')

    def tearDown(self):
        self.directory.cleanup()

    def test_before_stage_one_it_is_only_suggested(self):
        problems, out = self.fixture.check()
        self.assertEqual(problems, [])
        self.assertIn('Other-app', out)
        self.assertIn('iPhone', out)
        self.assertFalse(check_tour.ONE_RELEASE)

    def test_after_stage_one_it_is_required(self):
        problems, _ = self.fixture.check(one_release=True)
        self.assertEqual(len(problems), 1)
        self.assertIn('Other-app', problems[0])

    def test_the_line_satisfies_it_in_either_language(self):
        for body in ('Other-app: the iPhone gets it in U7\n', '另一端：iPhone 没有菜单栏，只在 Mac 上\n'):
            with self.subTest(body=body):
                self.assertEqual(self.fixture.check(body, one_release=True)[0], [])
        self.assertEqual(len(self.fixture.check('Other-app: <what>\n', one_release=True)[0]), 1)

    def test_a_commit_message_line_counts_too(self):
        self.fixture.git('-c', 'commit.gpgsign=false', 'commit', '-q', '--allow-empty', '-m', 'note\n\nOther-app: Mac only, no phone menu bar')
        self.assertEqual(self.fixture.check(one_release=True)[0], [])

    def test_nothing_visible_needs_no_line(self):
        self.fixture.git('checkout', '-q', 'main')
        self.fixture.git('checkout', '-q', '-b', 'plain')
        self.fixture.write(MAC_PAGE, 'struct Screen: View { let a = 1 }\n')
        self.fixture.commit('plain')
        problems, out = self.fixture.check(one_release=True)
        self.assertEqual(problems, [])
        self.assertNotIn('Other-app', out)


if __name__ == '__main__':
    unittest.main()
