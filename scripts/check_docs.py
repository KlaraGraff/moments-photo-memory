#!/usr/bin/env python3
"""Keep the documents agents read true to the repository.

The current documents are AGENTS.md and the Markdown files in docs/, except
docs/archive/ (history, never a reason to change code). In about a second:

paths        every repository path, source file name or test a current
             document names exists (gitignored local files count as existing);
ci-table     AGENTS.md's CI table lists exactly the workflows in
             .github/workflows;
tables       the checked tables in docs/architecture.md list exactly what
             they describe: the directories that hold Swift sources, the
             top-level folders, and the scripts/check_* checks;
doc-coupling with --base, on a pull request: a change to code that a
             document describes changes that document too, unless the pull
             request says why not with a line "Docs-not-needed: <reason>"
             in its description or in one of its commit messages.

Usage: check_docs.py [--base REF] [--pr-body-file FILE]
The pull request's description may also come in the PR_BODY variable.
"""
from __future__ import annotations

import argparse
import fnmatch
import urllib.parse
import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ARCHITECTURE = 'docs/architecture.md'

# Code that a document describes: when a pull request changes any of `code`
# (a path, or a folder ending in "/") it changes `doc` too, or says why not.
COUPLINGS = (
    {
        'code': ('.github/workflows/',),
        'doc': 'AGENTS.md',
        'why': 'AGENTS.md 的 CI 一节写着每个工作流什么时候跑、跑什么',
    },
    {
        'code': (
            'scripts/sharing_lab.py',
            'scripts/sharing_lab_helper.sh',
            'macos/Sources/Moments/Sharing/SharingLab.swift',
            'macos/MomentsCore/Sources/MomentsCore/SharingLab/',
        ),
        'doc': 'docs/sharing-lab.md',
        'why': 'docs/sharing-lab.md 写着共享实测的命令、文件和流程',
    },
)

# File names that count as source files when a document names one bare,
# without its folder. Other names (report.json, summary.md, app.log) are
# things a tool writes at run time, not files in the repository; a path with
# a folder is always checked.
SOURCE_SUFFIXES = {
    '.swift', '.py', '.sh', '.yml', '.yaml', '.xcstrings', '.xcconfig',
    '.plist', '.ckdb', '.mjs', '.entitlements',
}
# Bare names that mean Apple's generic file, not one in this repository.
GENERIC_NAMES = {'Info.plist'}
# Folder names that only this repository uses. A short path that starts
# with one of them (`MomentsCore/Sync`) is checked against the tree; one
# that starts with a common word (`Library/Caches`, `actions/cache`) is
# checked only when it names a source file.
REPO_ROOTS = {
    'macos', 'MomentsCore', 'Moments', 'Sources', 'Tests', 'MomentsTests',
    'MomentsUITests', 'MomentsCoreTests', 'workflows',
}
# The reason must be on the same line, and not the placeholder itself.
OVERRIDE = re.compile(r'^[ \t]*(?:Docs-not-needed|文档无需更新)[ \t]*[:：][ \t]*([^\s<].{2,}?)\s*$', re.I | re.M)
TEST_ID = re.compile(r'^(MomentsUITests|MomentsTests|MomentsCoreTests)/(\w+)(?:/(\w+))?$')
TABLE_ROW = re.compile(r'^\|\s*`([^`]+)`\s*\|(.*)\|\s*$')


class Problem:
    def __init__(self, file: str, line: int, message: str):
        self.file, self.line, self.message = file, line, message

    def show(self) -> str:
        if os.environ.get('GITHUB_ACTIONS'):
            text = self.message.replace('%', '%25').replace('\n', '%0A')
            return f'::error file={self.file},line={self.line}::{text}'
        return f'{self.file}:{self.line}: {self.message}'


class Repo:
    """The tracked files of a checkout, and what it ignores."""

    def __init__(self, root: Path):
        self.root = root
        # Tracked files and new ones not ignored yet, as long as they are on
        # disk, so a check before `git add` sees new files too.
        def listed(*extra: str) -> set[str]:
            out = subprocess.run(['git', 'ls-files', '-z', '--cached', *extra],
                                 cwd=root, capture_output=True, check=True).stdout
            return {name for name in out.decode().split('\0') if name and (root / name).exists()}
        tracked = listed()
        self.files = tracked | listed('--others', '--exclude-standard')
        self.dirs = set()
        for name in self.files:
            parts = name.split('/')
            for i in range(1, len(parts)):
                self.dirs.add('/'.join(parts[:i]))
        # Top-level folders from tracked files only: a local tool's folder
        # (.claude, .vscode) is not part of the repository.
        self.top = {name.split('/')[0] for name in tracked if '/' in name}
        self.dir_names = {d.rsplit('/', 1)[-1] for d in self.dirs}
        self.basenames = {name.rsplit('/', 1)[-1] for name in self.files}
        self.ignored_names = set()
        gitignore = root / '.gitignore'
        if gitignore.exists():
            for line in gitignore.read_text().splitlines():
                line = line.strip()
                if line and not line.startswith(('#', '!')):
                    self.ignored_names.add(line.strip('/').rsplit('/', 1)[-1])

    def exists(self, path: str) -> bool:
        path = path.strip('/')
        return path in self.files or path in self.dirs

    def ignored(self, paths: list[str]) -> set[str]:
        """Which of `paths` git ignores, as a file or as a folder."""
        if not paths:
            return set()
        asked = [p for path in paths for p in (path.strip('/'), path.strip('/') + '/')]
        result = subprocess.run(
            ['git', 'check-ignore', '--no-index', '--stdin'],
            cwd=self.root, input='\n'.join(asked) + '\n', capture_output=True, text=True,
        )
        return {line.rstrip('/') for line in result.stdout.splitlines()}

    def ends_with(self, suffix: str) -> bool:
        suffix = suffix.strip('/')
        return any(p == suffix or p.endswith('/' + suffix) for p in self.files | self.dirs)

    def text(self, path: str) -> str:
        return (self.root / path).read_text(encoding='utf-8')


def current_docs(repo: Repo) -> list[str]:
    docs = ['AGENTS.md'] if 'AGENTS.md' in repo.files else []
    docs += sorted(
        name for name in repo.files
        if name.startswith('docs/') and name.endswith('.md') and not name.startswith('docs/archive/')
    )
    return docs


def mentions(text: str):
    """(line, token) for every backticked span, link target and code word."""
    fenced = False
    for number, line in enumerate(text.splitlines(), 1):
        if line.lstrip().startswith('```'):
            fenced = not fenced
            continue
        if fenced:
            for word in line.split():
                yield number, word, True
            continue
        for span in re.findall(r'`([^`]+)`', line):
            for word in span.split():
                yield number, word, False
        for angled, plain in re.findall(r'\]\((?:<([^>]+)>|([^)\s]+))\)', re.sub(r'`[^`]*`', '', line)):
            yield number, 'link:' + urllib.parse.unquote(angled or plain), False


def classify(token: str, repo: Repo) -> tuple[str, str] | None:
    """What a token claims to be: ('link', p), ('path', p), ('suffix', p),
    ('name', n), ('test', id), or None when it is not a claim about the
    repository."""
    if token.startswith('link:'):
        target = token[5:].split('#', 1)[0]
        if not target or ':' in target or target.startswith('/'):
            return None  # an anchor, a URL, mailto: or an absolute path
        return ('link', target)
    token = token.lstrip('("\'').rstrip('.,;:)"\'')
    token = token.split('#', 1)[0]  # docs/x.md#heading, a.py#L3
    token = re.sub(r'(?::\d+(?:-\d+)?)+$', '', token)  # file.swift:120 or :120:5
    if token.startswith('./'):
        token = token[2:]
    if not token or any(c in token for c in '<>*{}$~%=@') or '://' in token:
        return None
    if token.startswith('../'):
        return ('relative', token)
    if token.startswith(('/', '-')) or token in {'.', '..'}:
        return None
    if '/' in token:
        first = token.split('/', 1)[0]
        if first in repo.top:
            return ('path', token)
        if first in REPO_ROOTS or Path(token).suffix in SOURCE_SUFFIXES:
            if repo.ends_with(token):
                return None  # a folder or file the tree has, e.g. MomentsTests/Sharing
            if TEST_ID.match(token):
                return ('test', token)
            return ('suffix', token)
        return None
    if (Path(token).suffix in SOURCE_SUFFIXES and token not in GENERIC_NAMES
            and re.fullmatch(r'[\w.+-]+', token)):
        return ('name', token)
    return None


def test_exists(test_id: str, repo: Repo) -> bool:
    target, cls, method = TEST_ID.match(test_id).groups()
    for name in repo.files:
        if not name.endswith('.swift') or f'/{target}/' not in f'/{name}':
            continue
        text = repo.text(name)
        if not re.search(rf'\bclass\s+{re.escape(cls)}\b', text):
            continue
        if method is None or re.search(rf'\bfunc\s+{re.escape(method)}\s*\(', text):
            return True
    return False


def check_paths(repo: Repo, doc: str, text: str, docs_dir: str, skip=frozenset()) -> list[Problem]:
    """`skip`: (line, token) pairs another check already reports on."""
    problems, unresolved = [], []
    for line, raw, in_code in mentions(text):
        if (line, raw) in skip:
            continue
        claim = classify(raw, repo)
        if claim is None:
            continue
        kind, value = claim
        if kind in ('link', 'relative'):
            # Relative to the document, like a link.
            target = os.path.normpath(f'{docs_dir}/{value}')
            if target == '.' or target == '..' or target.startswith('../'):
                continue  # the repository itself, or outside it (`cd ../..`)
            if kind == 'relative':
                first = target.split('/', 1)[0]
                root_file = '/' not in target and Path(target).suffix in SOURCE_SUFFIXES | {'.md'}
                if first not in repo.top and not root_file:
                    continue  # `../moments-wt`: relative to a shell, not to the document
            if not repo.exists(target):
                if kind == 'relative' and '/' not in target and target in repo.basenames:
                    continue  # `../project.yml` after a `cd` in a shell block
                unresolved.append((line, target, in_code))
        elif kind == 'test':
            if not test_exists(value, repo):
                problems.append(Problem(doc, line, (
                    f'文档里点名的测试 `{value}` 找不到了。测试改了名就把这里一起改掉；'
                    '测试删掉了就换一个还在的例子。')))
        elif kind == 'path':
            # A relative link may point next to the document.
            if not (repo.exists(value) or repo.exists(os.path.normpath(f'{docs_dir}/{value}'))):
                unresolved.append((line, value, in_code))
        elif kind == 'suffix':
            if not repo.ends_with(value):
                unresolved.append((line, value, in_code))
        elif kind == 'name':
            if value not in repo.basenames and value not in repo.ignored_names:
                problems.append(Problem(doc, line, (
                    f'文档提到的文件 `{value}` 在仓库里找不到。改了名或删了，就把文档一起改；'
                    '它是运行时生成的文件，就写出它所在的目录，或用 `<占位>` 写法。')))
    ignored = repo.ignored([value for _, value, _ in unresolved])
    for line, value, _ in unresolved:
        if value.strip('/') in ignored:
            continue
        problems.append(Problem(doc, line, (
            f'文档提到的路径 `{value}` 不存在。文件或目录改名、搬家、删掉时，把文档里的路径一起改；'
            '只是举例的话，用 `<占位>` 写法（比如 `scripts/<name>.py`）。')))
    return problems


def section(text: str, heading: str) -> list[tuple[int, str]]:
    lines, inside = [], False
    for number, line in enumerate(text.splitlines(), 1):
        if line.startswith('## '):
            inside = line[3:].strip() == heading
            continue
        if inside:
            lines.append((number, line))
    return lines


def ci_rows(repo: Repo) -> dict[str, int]:
    """The workflows AGENTS.md's CI table lists, with their lines."""
    if 'AGENTS.md' not in repo.files:
        return {}
    listed = {}
    for number, line in section(repo.text('AGENTS.md'), 'CI'):
        match = TABLE_ROW.match(line)
        if match and match.group(1).endswith(('.yml', '.yaml')):
            listed[match.group(1)] = number
    return listed


def check_ci_table(repo: Repo) -> list[Problem]:
    if 'AGENTS.md' not in repo.files:
        return []
    text = repo.text('AGENTS.md')
    listed = ci_rows(repo)
    actual = {name.rsplit('/', 1)[-1] for name in repo.files
              if name.startswith('.github/workflows/') and name.endswith(('.yml', '.yaml'))}
    heading = next((n for n, line in enumerate(text.splitlines(), 1) if line.strip() == '## CI'), 1)
    problems = []
    for name in sorted(actual - set(listed)):
        problems.append(Problem('AGENTS.md', heading, (
            f'新工作流 `{name}` 不在 CI 表里。在 AGENTS.md 的 CI 表加一行：它在哪跑、什么时候跑、跑什么。')))
    for name in sorted(set(listed) - actual):
        problems.append(Problem('AGENTS.md', listed[name], (
            f'CI 表里的 `{name}` 已经没有这个工作流了。删掉这一行，或改成它的新名字。')))
    return problems


def table_blocks(text: str):
    """Each `<!-- NAME: ARG -->` … `<!-- end NAME -->` block: name, arg, rows."""
    lines = text.splitlines()
    i = 0
    while i < len(lines):
        start = re.match(r'^<!--\s*(directories|checks):\s*(\S+)\s*-->$', lines[i].strip())
        if not start:
            i += 1
            continue
        name, arg, begin = start.group(1), start.group(2), i + 1
        rows, i = {}, i + 1
        while i < len(lines) and not re.match(rf'^<!--\s*end {name}\s*-->$', lines[i].strip()):
            match = TABLE_ROW.match(lines[i])
            if match:
                cells = [c.strip() for c in match.group(2).split('|')]
                rows[match.group(1)] = (i + 1, cells)
            i += 1
        yield name, arg, begin, rows
        i += 1


def swift_dirs(repo: Repo, root: str) -> set[str]:
    found = set()
    for name in repo.files:
        if name.endswith('.swift') and (name.startswith(root + '/')):
            found.add(name.rsplit('/', 1)[0])
    return found


def check_tables(repo: Repo) -> list[Problem]:
    if ARCHITECTURE not in repo.files:
        return [Problem(ARCHITECTURE, 1, '架构地图不见了。它是后来的人找文件的入口，请恢复。')]
    text = repo.text(ARCHITECTURE)
    problems, seen = [], set()
    for name, arg, begin, rows in table_blocks(text):
        seen.add((name, arg))
        if name == 'directories':
            expected = repo.top if arg == '.' else swift_dirs(repo, arg)
            what = '顶层目录' if arg == '.' else '放 Swift 源码的目录'
        else:
            expected = {f for f in repo.files if fnmatch.fnmatch(f, arg)}
            what = '检查脚本'
        for missing in sorted(expected - set(rows)):
            problems.append(Problem(ARCHITECTURE, begin, (
                f'{what} `{missing}` 还没写进架构地图。在这张表里加一行，用一句话说清它管什么，'
                '让后来的人不用读代码就知道去哪改。')))
        for stale in sorted(set(rows) - expected):
            problems.append(Problem(ARCHITECTURE, rows[stale][0], (
                f'表里的 `{stale}` 已经不存在了。删掉这一行，或改成它的新位置。')))
        for key, (line, cells) in rows.items():
            if key in expected and not any(cells):
                problems.append(Problem(ARCHITECTURE, line, f'`{key}` 这一行还没写它管什么。'))
    for needed in (('directories', 'macos/Sources/Moments'),
                   ('directories', 'macos/MomentsCore/Sources/MomentsCore'),
                   ('directories', '.'), ('checks', 'scripts/check_*')):
        if needed not in seen:
            problems.append(Problem(ARCHITECTURE, 1, (
                f'架构地图里少了受检查的表 `<!-- {needed[0]}: {needed[1]} -->`。')))
    return problems


def changed_files(root: Path, base: str) -> list[str]:
    out = subprocess.run(['git', 'diff', '--name-only', f'{base}...HEAD'],
                         cwd=root, capture_output=True, text=True, check=True).stdout
    return [line for line in out.splitlines() if line]


def override_reason(root: Path, base: str, body: str) -> str | None:
    messages = subprocess.run(['git', 'log', '--format=%B', f'{base}..HEAD'],
                              cwd=root, capture_output=True, text=True, check=True).stdout
    for text in (body, messages):
        for match in OVERRIDE.finditer(text or ''):
            reason = match.group(1).strip()
            if not reason.strip('"\'“”「」`').startswith('<'):
                return reason
    return None


def check_coupling(changed: list[str], reason: str | None) -> list[Problem]:
    if reason:
        print(f'文档同步检查：按 PR 里写的原因放行（{reason}）')
        return []
    problems = []
    touched = set(changed)
    for rule in COUPLINGS:
        hits = [f for f in changed if any(f == c or (c.endswith('/') and f.startswith(c)) for c in rule['code'])]
        if hits and rule['doc'] not in touched:
            problems.append(Problem(hits[0], 1, (
                f'改了 {", ".join(f"`{h}`" for h in hits[:3])}{" 等" if len(hits) > 3 else ""}，'
                f'但没改 `{rule["doc"]}`（{rule["why"]}）。把文档里受影响的地方一起改掉；'
                '确实不需要改的话，在 PR 描述或提交说明里加一行 '
                '`Docs-not-needed: <原因>` 再推一次或编辑一下 PR 描述。')))
    return problems


def run(repo: Repo, base: str | None = None, body: str = '') -> list[Problem]:
    problems = []
    docs = current_docs(repo)
    ci = {(line, name) for name, line in ci_rows(repo).items()}
    for doc in docs:
        skip = ci if doc == 'AGENTS.md' else frozenset()
        problems += check_paths(repo, doc, repo.text(doc), str(Path(doc).parent), skip)
    problems += check_ci_table(repo)
    problems += check_tables(repo)
    if base:
        problems += check_coupling(changed_files(repo.root, base), override_reason(repo.root, base, body))
    return problems


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    parser.add_argument('--base', help='the branch a pull request merges into, e.g. origin/main')
    parser.add_argument('--pr-body-file', help="a file holding the pull request's description")
    args = parser.parse_args(argv)
    body = os.environ.get('PR_BODY', '')
    if args.pr_body_file:
        body = Path(args.pr_body_file).read_text(encoding='utf-8')
    repo = Repo(ROOT)
    try:
        problems = run(repo, args.base, body)
    except subprocess.CalledProcessError as error:
        print(f'文档检查没能读到 git 历史（{" ".join(error.cmd)}）：{error.stderr or ""}'.strip())
        print('--base 要写成一个存在的分支，例如先 `git fetch origin main` 再用 `--base origin/main`。')
        return 2
    for problem in problems:
        print(problem.show())
    if problems:
        print(f'文档检查：{len(problems)} 处要改（规则见 AGENTS.md 的「Docs and design checks」）。')
        return 1
    print(f'文档检查通过：{len(current_docs(repo))} 份现行文档。')
    return 0


if __name__ == '__main__':
    sys.exit(main())
