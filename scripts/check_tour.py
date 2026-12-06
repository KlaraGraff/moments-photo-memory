#!/usr/bin/env python3
"""Keep the release tour complete: a pull request that adds a page, sheet,
alert, confirmation, popover, menu, file panel, inspector or empty state to
the app also adds a stop for it to the tour, so the overview image before a
release shows it.

  python3 scripts/check_tour.py --base origin/main   # a pull request (guard.yml)
  python3 scripts/check_tour.py                      # the tour file alone

The tour is macos/Tests/MomentsUITests/MomentsVisualTourUITests.swift
(scripts/preflight.py runs it). A new surface counts when a changed app
file has more of the calls below than before (comments do not count), so
moving one within a file passes. A page is a new `struct …Screen` or
`struct …Page` view. When a change truly needs no new stop (a sheet that replaced
another the tour already opens, say), a line `Tour-not-needed: <reason>` in
the pull request's description or a commit message lets it through;
guard.yml runs again when the description is edited.

Without --base it checks the tour itself: every group number used once.
"""
from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
TOUR = 'macos/Tests/MomentsUITests/MomentsVisualTourUITests.swift'
APP = 'macos/Sources/Moments/'
SURFACES = {
    'sheet': r'\.sheet\s*\(',
    'alert': r'\.alert\s*\(',
    'confirmationDialog': r'\.confirmationDialog\s*\(',
    'popover': r'\.popover\s*\(',
    'contextMenu': r'\.contextMenu\s*[{(]',
    'Menu': r'\bMenu\s*[({]',
    'fileImporter': r'\.fileImporter\s*\(',
    'fileExporter': r'\.fileExporter\s*\(',
    'inspector': r'\.inspector\s*\(',
    'ContentUnavailableView': r'\bContentUnavailableView\s*[({]',
    'page': r'\bstruct\s+\w+(?:Screen|Page)\s*:[^{]*\bView\b',
}
OVERRIDE = re.compile(r'^\s*Tour-not-needed:\s*(.+)$', re.MULTILINE)


def git(*args: str, root: Path = ROOT) -> str:
    return subprocess.run(['git', *args], cwd=root, capture_output=True, text=True, check=True).stdout


def without_comments(text: str) -> str:
    """Swift code with its comments taken out: `/* … */` blocks, and `//` to
    the end of a line when it is not inside a string."""
    text = re.sub(r'/\*.*?\*/', ' ', text, flags=re.DOTALL)
    lines = []
    for line in text.splitlines():
        in_string, escaped, cut = False, False, len(line)
        for index, char in enumerate(line):
            if escaped:
                escaped = False
            elif char == '\\':
                escaped = in_string
            elif char == '"':
                in_string = not in_string
            elif not in_string and line.startswith('//', index):
                cut = index
                break
        lines.append(line[:cut])
    return '\n'.join(lines)


def count(text: str) -> dict[str, int]:
    code = without_comments(text)
    return {name: len(re.findall(pattern, code)) for name, pattern in SURFACES.items()}


def file_at(ref: str, path: str, root: Path = ROOT) -> str:
    done = subprocess.run(['git', 'show', f'{ref}:{path}'], cwd=root, capture_output=True, text=True)
    return done.stdout if done.returncode == 0 else ''


def new_surfaces(base: str, root: Path = ROOT) -> list[tuple[str, str, int]]:
    """(file, kind, how many more) for each app file with more surfaces."""
    point = git('merge-base', base, 'HEAD', root=root).strip()
    changed = git('diff', '--name-only', f'{point}...HEAD', root=root).splitlines()
    found = []
    for path in changed:
        if not (path.startswith(APP) and path.endswith('.swift')):
            continue
        before, after = count(file_at(point, path, root)), count(file_at('HEAD', path, root))
        for kind in SURFACES:
            if after[kind] > before[kind]:
                found.append((path, kind, after[kind] - before[kind]))
    return found


def override_reason(base: str, body: str, root: Path = ROOT) -> str | None:
    messages = git('log', '--format=%B', f'{base}..HEAD', root=root)
    for text in (body, messages):
        for match in OVERRIDE.finditer(text or ''):
            reason = match.group(1).strip()
            if not reason.strip('"\'“”「」`').startswith('<'):
                return reason
    return None


def tour_groups(text: str) -> list[str]:
    return re.findall(r'\bbegin\("(\d+)"', text)


def report(file: str, message: str) -> str:
    if os.environ.get('GITHUB_ACTIONS'):
        return f'::error file={file},line=1::{message}'
    return f'{file}: {message}'


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    parser.add_argument('--base', help='the branch a pull request merges into, e.g. origin/main')
    args = parser.parse_args(argv)
    problems = []
    tour_file = ROOT / TOUR
    if not tour_file.exists():
        problems.append(report(TOUR, '巡检测试不见了：scripts/preflight.py 靠它出发版前的总览图。'))
    else:
        groups = tour_groups(tour_file.read_text(encoding='utf-8'))
        twice = sorted({g for g in groups if groups.count(g) > 1})
        if twice:
            problems.append(report(TOUR, f'巡检里组号 {", ".join(twice)} 用了不止一次：每组用自己的号，总览图按号排。'))
    if args.base:
        found = new_surfaces(args.base)
        touched = TOUR in git('diff', '--name-only', f'{args.base}...HEAD').splitlines()
        reason = override_reason(args.base, os.environ.get('PR_BODY', ''))
        if found and not touched:
            if reason:
                print(f'巡检检查：按 PR 里写的原因放行（{reason}）')
            else:
                for path, kind, more in found:
                    problems.append(report(path, (
                        f'新加了 {more} 处 `{kind}`（页面、弹窗、菜单或空状态），发版前的巡检还没有它。'
                        f'在 `{TOUR}` 里加一站：打开它，`shot("NN", "中文名")` 截一张，再关掉；'
                        '这样发版前的总览图里有它。确实不用加（比如只是换了写法），'
                        '在 PR 描述或提交说明里加一行 `Tour-not-needed: <原因>`。')))
    for problem in problems:
        print(problem)
    if problems:
        return 1
    print('巡检检查通过。' + ('' if args.base else '（没给 --base，只查了巡检本身）'))
    return 0


if __name__ == '__main__':
    sys.exit(main())
