#!/usr/bin/env python3
"""Hold the app to its shared design, shared components and architecture.

Reads the Swift sources and String Catalogs (comments and string contents
are ignored) and fails, in about a second, when code adds:

  UI            a hard-coded colour, system colour, font size or animation;
                a bare spinner, a system text field or a sheet without the
                shared shell; an NSAlert; a shadow that is not Paper's
  architecture  logging around MomentsLog, a save that can fail silently,
                image decoding outside the shared decoders, a whole-table
                @Query of photos or faces in a view, UI or Apple-only
                frameworks in MomentsCore, AppKit in a file the iPhone app
                shares
  copy          a catalog entry without German or Chinese, 章节 for Chapters

Code that broke a rule before the rule existed is listed per rule and file
in scripts/design_baseline.json. A file may only go down on that list:
more cases than listed fails, and so does fewer in a file the pull request
changed (run --update to lower the list, so nobody can add the case back
later). A single line that truly needs an exception says so on that line or
the line above:
    // design-allow: <rule> <reason>

Usage:
  check_design.py [--base REF]   check; with --base, mark lines the branch added
                                 and hold the files it changed to the list
  check_design.py --update       lower the list to what is left (never raises
                                 a rule's total)
  check_design.py --list RULE    print every listed case of one rule
"""
from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APP = 'macos/Sources/Moments/'
CORE = 'macos/MomentsCore/Sources/MomentsCore/'
DESIGN = APP + 'Design/'
BASELINE = 'scripts/design_baseline.json'
SHARED_LIST = 'macos/ios-shared-sources.txt'
UI_SPEC = 'docs/ui-quality-principles.md'

SYSTEM_COLORS = r'(?:red|green|blue|orange|yellow|purple|pink|gray|grey|teal|mint|indigo|brown|cyan)'


class Rule:
    def __init__(self, rule_id, scope, pattern, message, exclude=(), flags=0):
        self.id = rule_id
        self.scope = scope            # 'app-ui', 'app', 'app+core', 'core'
        self.pattern = re.compile(pattern, flags) if isinstance(pattern, str) else pattern
        self.message = message
        self.exclude = tuple(exclude)

    def applies(self, path: str) -> bool:
        if any(path == e or path.startswith(e) for e in self.exclude):
            return False
        if self.scope == 'app-ui':
            return path.startswith(APP) and not path.startswith(DESIGN)
        if self.scope == 'app':
            return path.startswith(APP)
        if self.scope == 'core':
            return path.startswith(CORE)
        return path.startswith((APP, CORE))


LINE_RULES = [
    Rule('color-literal', 'app-ui',
         # Numbers written in; a colour computed from values (a synthetic
         # thumbnail's hue) is not a design value.
         r'\b(?:Color|NSColor|UIColor|CGColor)\s*\(\s*(?:\.\w+\s*,\s*)?(?:red|hue|white|srgbRed|calibratedRed|'
         r'deviceRed|displayP3Red|calibratedWhite|genericGray|calibratedHue|deviceWhite)\s*:\s*[\d.]|#colorLiteral',
         '颜色写死了。用 Paper 色板里有名字的颜色（Paper.ink、muted、accent、canvas、raised、well、line、'
         'shadow…，见 macos/Sources/Moments/Design/Paper.swift）。色板里没有合适的，先在 Paper 里加一个'
         '有名字、写明用途的颜色；新颜色要 maple 看过。'),
    Rule('system-color', 'app-ui',
         rf'\b(?:Color|NSColor)\.(?:{SYSTEM_COLORS}|system[A-Z]\w*)\b|'
         rf'\b(?:foregroundStyle|foregroundColor|fill|tint|background|stroke|strokeBorder|border)\(\s*\.{SYSTEM_COLORS}\b',
         '用了系统颜色（.red、.green…），它不在 Paper 色板里，和暖纸配色不搭。换成 Paper 里的颜色；'
         '表示出错、成功这类状态的颜色还没进色板，先问 maple 定。压在照片或强调色上的白字可以用 .white。'),
    Rule('font-size', 'app-ui',
         r'\.system\(\s*size\s*:|\bFont\.custom\(|\.custom\(\s*"|\bNSFont\.(?:systemFont|boldSystemFont|'
         r'monospacedSystemFont)\(\s*ofSize|\bNSFont\(\s*name\s*:',
         '字号写死了。正文和说明用系统文字档（.body、.callout、.subheadline、.caption…，会跟着系统的字号'
         '设置走）；页面标题用 PaperScreenHeader，弹窗标题用 PaperSheet。需要一档新的标题字号，先在 Paper '
         '里加一个有名字的档位。'),
    Rule('animation-literal', 'app-ui',
         r'(?<![\w.])(?:Animation)?\.(?:easeInOut|easeIn|easeOut|linear|spring|interpolatingSpring|'
         r'interactiveSpring|snappy|smooth|bouncy|timingCurve)\b(?!\s*:)|\bwithAnimation\s*\{|\.animation\(\s*\.default\b',
         '动画写了自己的时长或曲线。从 Motion 的八档里选（Motion.press、quick、move、open、close、toss、'
         'pop；淡入淡出用 Motion.fadeIn、fadeOut、settle），并用 Motion.animation(_, reduceMotion:) 包一层，'
         '让「减弱动态效果」打开时不播。不带参数的 withAnimation { } 用的是系统默认动画，也要换成 Motion '
         '的档位。档位不够用，先改 MotionTempo.swift 并让 maple 看过。'),
    Rule('raw-spinner', 'app-ui',
         r'\bProgressView\s*\((?!\s*(?:value|timerInterval)\s*:)|\bProgressView\s*\{',
         '直接用了系统的转圈 ProgressView。等待状态用 WaitingIndicator：0.4 秒内不显示，之后是居中的小圆底'
         '转圈，2 秒后再说明在等什么（maple 定的三档）。带进度的进度条 ProgressView(value:) 不受影响。'),
    Rule('rounded-field', 'app-ui',
         r'\.textFieldStyle\(\s*\.roundedBorder\b|\bRoundedBorderTextFieldStyle\b',
         '输入框用了系统圆角框。用 .textFieldStyle(.paper)：浅色底，聚焦时边缘加深、外面一圈淡光，'
         '全 App 一样。贴在文字里的就地编辑可以用 .plain。'),
    Rule('ns-alert', 'app-ui',
         r'\bNSAlert\s*\(',
         '用了 AppKit 的 NSAlert。提示和确认用 SwiftUI 的 .alert 或 .confirmationDialog，'
         '让样子、按钮顺序和快捷键全 App 一致。'),
    Rule('shadow', 'app-ui',
         re.compile(r'\.shadow\((?![^)\n]*\b(?:Paper|LibraryPalette)\.shadow\b)'),
         '阴影没用 Paper 的暖色（Paper.shadow），会是冷灰或黑色。卡片用 paperCard，浮在地图上的面板用 '
         'paperFloatingPanel；确实要自己画阴影，颜色用 Paper.shadow 加透明度。'),
    Rule('log', 'app+core',
         r'(?<![\w.])(?:print|debugPrint|NSLog|os_log)\s*\(|(?<![\w.])Logger\s*\(',
         '日志要走 MomentsLog（App 唯一的日志出口，进系统日志和诊断报告，并去掉个人信息）。print、NSLog '
         '或自建 Logger 的输出进不了诊断，还可能把个人数据打到控制台。',
         exclude=(APP + 'Diagnostics/MomentsLog.swift',)),
    Rule('silent-save', 'app',
         r'\btry\?\s*(?:[\w.?]*\.)?\w*[cC]ontext\??\.save\(\s*\)',
         '保存用 context.saveOrReport()：失败会记日志并在窗口底部提示，改动留在屏幕上等下一次保存，'
         '不会像 try? save() 那样悄悄丢掉。',
         exclude=(APP + 'Diagnostics/SaveProblems.swift',)),
    Rule('image-decode', 'app',
         r'\b(?:NSImage|UIImage)\s*\(\s*(?:contentsOf|contentsOfFile|data|byReferencing)\b|'
         r'\bCGImageSourceCreate(?:WithURL|WithData|Incremental)\b',
         '直接解码图片了。图片要在主线程外解码：用 ImageDecoding 和 ThumbnailCache，从 Apple 照片取图用 '
         'PhotoKitAssetSource。只读元数据、不解码像素的话，在这一行加 '
         '`// design-allow: image-decode 只读元数据`。',
         exclude=(APP + 'Library/ImageDecoding.swift', APP + 'Library/ThumbnailCache.swift',
                  APP + 'Import/Photos/PhotoKitAssetSource.swift')),
    Rule('whole-table-query', 'app',
         # Matched on the attribute joined with the declaration after it.
         r'@Query\b.*?\bvar\s+\w+\s*:\s*\[\s*(?:MediaItem|FaceObservation)\s*\]',
         '页面用 @Query 整表读照片或人脸，5 万张时会卡住主线程。照片列表读 LibraryStore，搭页面读 '
         'PhotoReplica 的记录（见 docs/architecture.md 的 shared paths）。'),
    Rule('core-import', 'core',
         r'^\s*import\s+(?:SwiftUI|AppKit|UIKit|SwiftData|Photos|PhotosUI|Vision|MapKit|CloudKit|CoreImage|'
         r'ImageIO|AVFoundation|CoreML)\b',
         'MomentsCore 要在 Linux 上编译，还要给 iPhone 共用：不能引界面或 Apple 专属框架。要用就放进 '
         'App（macos/Sources/Moments），或包在 #if canImport(...) 里并给 Linux 留一条路。'),
]

CATALOG_LANGUAGES = ('de', 'zh-Hans')
GLOSSARY = (
    ('章节', '篇章', 'Chapters 的中文是「篇章」，不用「章节」（maple 定的）。'),
)


class Finding:
    def __init__(self, rule: str, path: str, line: int, text: str, message: str):
        self.rule, self.path, self.line, self.text, self.message = rule, path, line, text, message


# ---------------------------------------------------------------- reading Swift

TOKEN = re.compile(r'//[^\n]*|/\*|(#*)("""|")')


def code_only(source: str) -> str:
    """The source with comments and string contents blanked to spaces, so
    line numbers stay and no word inside a comment or string can match.
    String interpolations count as code."""
    out, i, n = [], 0, len(source)
    while i < n:
        match = TOKEN.search(source, i)
        if not match:
            out.append(source[i:])
            break
        out.append(source[i:match.start()])
        token = match.group(0)
        if token.startswith('//'):
            out.append(' ' * len(token))
            i = match.end()
        elif token == '/*':
            depth, j = 1, match.end()
            while j < n and depth:
                if source.startswith('/*', j):
                    depth, j = depth + 1, j + 2
                elif source.startswith('*/', j):
                    depth, j = depth - 1, j + 2
                else:
                    j += 1
            out.append(blank(source[match.start():j]))
            i = j
        else:
            hashes, quote = match.group(1), match.group(2)
            j, closing = match.end(), quote + hashes
            escape = '\\' + hashes
            body = []
            while j < n:
                if source.startswith(closing, j):
                    break
                if source.startswith(escape + '(', j):
                    # \( ... ) interpolation: keep it as code.
                    k, depth = j + len(escape) + 1, 1
                    while k < n and depth:
                        depth += {'(': 1, ')': -1}.get(source[k], 0)
                        k += 1
                    body.append(source[j:k])
                    j = k
                    continue
                if source.startswith(escape, j):
                    body.append(blank(source[j:j + len(escape) + 1]))
                    j += len(escape) + 1
                    continue
                if quote == '"' and source[j] == '\n':
                    break  # unterminated single-line string: stop at the line end
                body.append(blank(source[j]))
                j += 1
            out.append(hashes + quote + ''.join(body))
            if source.startswith(closing, j):
                out.append(closing)
                j += len(closing)
            i = j
    return ''.join(out)


def blank(text: str) -> str:
    return re.sub(r'[^\n]', ' ', text)


ALLOW = re.compile(r'//\s*design-allow:\s*([\w-]+)\s+(\S.*)$')


def allowances(source: str) -> dict[int, set[str]]:
    """Lines (1-based) where a rule is allowed: the comment's line and the next."""
    allowed = defaultdict(set)
    for number, line in enumerate(source.splitlines(), 1):
        match = ALLOW.search(line)
        if match:
            allowed[number].add(match.group(1))
            allowed[number + 1].add(match.group(1))
    return allowed


def guarded_lines(code: str, guards: re.Pattern) -> set[int]:
    """Lines inside an `#if` whose condition matches `guards` (or its #else)."""
    inside, stack = set(), []
    for number, line in enumerate(code.splitlines(), 1):
        stripped = line.strip()
        if stripped.startswith('#if'):
            stack.append(bool(guards.search(stripped)))
        elif stripped.startswith('#endif'):
            if stack:
                stack.pop()
        elif any(stack):
            inside.add(number)
    return inside


CORE_GUARDS = re.compile(r'canImport|os\(')
MAC_GUARDS = re.compile(r'os\(macOS\)|canImport\(AppKit\)')


def scan_swift(path: str, source: str, shared: bool) -> list[Finding]:
    code = code_only(source)
    lines = source.splitlines()
    code_lines = code.splitlines()
    allowed = allowances(source)
    findings = []
    core_guarded = guarded_lines(code, CORE_GUARDS) if path.startswith(CORE) else set()
    for rule in LINE_RULES:
        if not rule.applies(path):
            continue
        for number, line in enumerate(code_lines, 1):
            if rule.id == 'whole-table-query':
                if '@Query' not in line:
                    continue
                # The attribute and the declaration it belongs to: the first
                # `var` after it, perhaps a few lines down.
                joined = ' '.join(code_lines[number - 1:number + 5])
                start = joined.index('@Query')
                declared = re.compile(r'\bvar\s+\w+\s*:\s*([^={\n]*)').search(joined, start)
                element = re.match(r'\s*\[\s*(\w+)\s*\]', declared.group(1)) if declared else None
                if not element or element.group(1) not in ('MediaItem', 'FaceObservation'):
                    continue
            elif not rule.pattern.search(line):
                continue
            if rule.id in allowed.get(number, ()):
                continue
            if rule.id == 'core-import' and number in core_guarded:
                continue
            findings.append(Finding(rule.id, path, number, lines[number - 1].strip(), rule.message))
    if path.startswith(APP) and not path.startswith(DESIGN):
        findings += sheet_shell(path, code_lines, lines, allowed)
    if shared:
        mac_guarded = guarded_lines(code, MAC_GUARDS)
        for number, line in enumerate(code_lines, 1):
            if re.match(r'\s*import\s+AppKit\b', line) and number not in mac_guarded \
                    and 'ios-shared' not in allowed.get(number, ()):
                findings.append(Finding('ios-shared', path, number, lines[number - 1].strip(), (
                    f'这个文件在 iPhone 共用清单里（{SHARED_LIST}），不能直接 import AppKit。'
                    '包进 #if os(macOS)，或把 Mac 专属的部分搬出这个文件。')))
    return findings


SHEET_STRUCT = re.compile(r'\bstruct\s+(\w+Sheet)\s*(?:<[^>]*>)?\s*:\s*(?:[\w.]+\s*,\s*)*View\b')


def sheet_shell(path, code_lines, lines, allowed) -> list[Finding]:
    """A view named *Sheet in a file that never uses PaperSheet."""
    if any('PaperSheet' in line for line in code_lines):
        return []
    findings = []
    for number, line in enumerate(code_lines, 1):
        match = SHEET_STRUCT.search(line)
        if match and 'sheet-shell' not in allowed.get(number, ()):
            findings.append(Finding('sheet-shell', path, number, lines[number - 1].strip(), (
                f'弹窗 {match.group(1)} 没用统一外壳。用 PaperSheet（衬线标题、统一边距、底部按钮条），'
                '让所有弹窗的标题、边距和按钮位置一样。')))
    return findings


# ---------------------------------------------------------------- catalogs

def scan_catalog(path: str, text: str) -> list[Finding]:
    findings = []
    data = json.loads(text)
    lines = text.splitlines()

    def line_of(needle: str) -> int:
        quoted = json.dumps(needle, ensure_ascii=False)
        for number, line in enumerate(lines, 1):
            if quoted in line:
                return number
        return 1

    for key, entry in data.get('strings', {}).items():
        if entry.get('shouldTranslate') is False:
            continue
        if not re.search(r'[^\W\d_]', re.sub(r'%(\d+\$)?(lld|ld|d|@|f|\.\df)', '', key)):
            continue
        localizations = entry.get('localizations', {})
        missing = [lang for lang in CATALOG_LANGUAGES if not translated(localizations.get(lang))]
        if missing and entry.get('extractionState') != 'stale':
            names = '、'.join({'de': '德文', 'zh-Hans': '中文'}[m] for m in missing)
            findings.append(Finding('catalog-languages', path, line_of(key), key, (
                f'字串「{key}」少了{names}。用 scripts/add_translations.py 补上：英文是键，中文和德文都要有。')))
        for value in values(localizations.get('zh-Hans')):
            for wrong, right, why in GLOSSARY:
                if wrong in value:
                    findings.append(Finding('glossary', path, line_of(value), value, (
                        f'中文「{value}」里用了「{wrong}」，应为「{right}」。{why}')))
    return findings


def values(localization) -> list[str]:
    if not localization:
        return []
    found = []
    unit = localization.get('stringUnit')
    if unit and unit.get('value'):
        found.append(unit['value'])
    for variation in localization.get('variations', {}).values():
        for case in variation.values():
            found += values(case)
    return found


def translated(localization) -> bool:
    return bool(values(localization))


# ---------------------------------------------------------------- the repository

def tracked(root: Path) -> list[str]:
    out = subprocess.run(['git', 'ls-files', '-z', '--cached', '--others', '--exclude-standard'],
                         cwd=root, capture_output=True, check=True).stdout
    return sorted(n for n in out.decode().split('\0') if n and (root / n).exists())


def shared_files(root: Path) -> set[str]:
    path = root / SHARED_LIST
    if not path.exists():
        return set()
    return {APP + line.strip() for line in path.read_text().splitlines()
            if line.strip() and not line.lstrip().startswith('#')}


def scan(root: Path) -> list[Finding]:
    files = tracked(root)
    shared = shared_files(root)
    findings = []
    for path in files:
        if path.endswith('.swift') and path.startswith((APP, CORE)):
            source = (root / path).read_text(encoding='utf-8')
            findings += scan_swift(path, source, path in shared)
        elif path.endswith('.xcstrings') and path.startswith('macos/'):
            findings += scan_catalog(path, (root / path).read_text(encoding='utf-8'))
    present = set(files)
    for path in sorted(shared - present):
        findings.append(Finding('ios-shared', SHARED_LIST, 1, path, (
            f'iPhone 共用清单里的 {path[len(APP):]} 不存在了。文件改名或搬走时，把清单一起改。')))
    return findings


def counts(findings) -> dict[str, dict[str, int]]:
    table = defaultdict(lambda: defaultdict(int))
    for f in findings:
        table[f.rule][f.path] += 1
    return {rule: dict(sorted(files.items())) for rule, files in sorted(table.items())}


def load_baseline(root: Path) -> dict[str, dict[str, int]]:
    path = root / BASELINE
    if not path.exists():
        return {}
    return json.loads(path.read_text())['rules']


def write_baseline(root: Path, table) -> None:
    data = {
        'about': ('Cases that broke a design rule before scripts/check_design.py existed, per rule and '
                  'file. Numbers may only go down: run `python3 scripts/check_design.py --update` after '
                  'fixing some. Never raise one by hand.'),
        'rules': table,
    }
    (root / BASELINE).write_text(json.dumps(data, ensure_ascii=False, indent=1, sort_keys=False) + '\n')


def added_lines(root: Path, base: str) -> dict[str, set[int]]:
    out = subprocess.run(['git', 'diff', '-U0', '--no-color', f'{base}...HEAD'],
                         cwd=root, capture_output=True, text=True, check=True).stdout
    added, current = defaultdict(set), None
    for line in out.splitlines():
        if line.startswith('+++ '):
            current = line[6:] if line.startswith('+++ b/') else None
        elif line.startswith('@@') and current:
            match = re.search(r'\+(\d+)(?:,(\d+))?', line)
            start, length = int(match.group(1)), int(match.group(2) or 1)
            added[current].update(range(start, start + length))
    return added


def changed_paths(root: Path, base: str) -> set[str]:
    out = subprocess.run(['git', 'diff', '--name-only', '--no-color', f'{base}...HEAD'],
                         cwd=root, capture_output=True, text=True, check=True).stdout
    return {line for line in out.splitlines() if line}


def show(path: str, line: int, message: str) -> str:
    if os.environ.get('GITHUB_ACTIONS'):
        return f'::error file={path},line={line}::{message}'.replace('\n', '%0A')
    return f'{path}:{line}: {message}'


def compare(findings, baseline, new_lines=None, changed=None):
    """(problems, places the branch must lower on the list, places anyone may).

    A file with fewer cases than listed has to be lowered by the branch that
    changed it. Elsewhere, such as on `main` after two branches each fixed a
    case in one file, it is only a note: the next change there lowers it."""
    current = counts(findings)
    by_place = defaultdict(list)
    for f in findings:
        by_place[(f.rule, f.path)].append(f)
    problems, lower, may_lower = [], [], []
    for rule in sorted(set(current) | set(baseline)):
        now, before = current.get(rule, {}), baseline.get(rule, {})
        for path in sorted(set(now) | set(before)):
            have, listed = now.get(path, 0), before.get(path, 0)
            if have > listed:
                cases = by_place[(rule, path)]
                # Lines this branch added, when known; otherwise every case
                # in the file, since any of them may be the new one.
                fresh = [c for c in cases if new_lines and c.line in new_lines.get(path, set())]
                head = (f'[{rule}] 这个文件名单上有 {listed} 处，现在 {have} 处。' if listed
                        else f'[{rule}] ')
                for case in fresh or cases:
                    problems.append(show(path, case.line, head + case.message + f'\n    {case.text}'))
            elif have < listed:
                line = f'{rule} · {path}: 名单 {listed} 处，现在 {have} 处'
                if changed is not None and path in changed:
                    lower.append(line)
                else:
                    may_lower.append(line)
    return problems, lower, may_lower


def update(root: Path, findings) -> int:
    baseline = load_baseline(root)
    current = counts(findings)
    raised = []
    for rule, files in current.items():
        total, before = sum(files.values()), sum(baseline.get(rule, {}).values())
        if total > before:
            raised.append(f'{rule}: 名单共 {before} 处，现在 {total} 处')
    if raised:
        print('名单只能变短，这次不能更新：')
        for line in raised:
            print('  ' + line)
        print('先把新加的改掉，或在确实要例外的那一行写 `// design-allow: <规则> <原因>`。')
        return 1
    write_baseline(root, current)
    print(f'名单已按现状更新：{sum(sum(f.values()) for f in current.values())} 处（{BASELINE}）。')
    return 0


def main(argv=None, root: Path = ROOT) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    parser.add_argument('--base', help='the branch a pull request merges into, e.g. origin/main')
    parser.add_argument('--update', action='store_true', help='lower the list to what is left')
    parser.add_argument('--list', metavar='RULE', help='print every case of one rule')
    args = parser.parse_args(argv)
    findings = scan(root)
    if args.list:
        for f in findings:
            if f.rule == args.list:
                print(f'{f.path}:{f.line}: {f.text}')
        return 0
    if args.update:
        return update(root, findings)
    new_lines = changed = None
    if args.base:
        try:
            new_lines, changed = added_lines(root, args.base), changed_paths(root, args.base)
        except subprocess.CalledProcessError:
            print(f'读不到 {args.base} 的历史（先 `git fetch origin main`）。')
            return 2
    problems, lower, may_lower = compare(findings, load_baseline(root), new_lines, changed)
    for problem in problems:
        print(problem)
    if lower:
        print('这次改动让这些地方比名单上少了，好事。请跑 `python3 scripts/check_design.py --update` '
              '把名单收紧，和这次改动一起提交，免得以后有人又加回去：')
        for line in lower:
            print('  ' + line)
    if may_lower:
        print('提示：这些地方已经比名单上少了（不算错），下次改到这些文件时跑 --update 收紧：')
        for line in may_lower:
            print('  ' + line)
    if problems or lower:
        print(f'规范检查：{len(problems)} 处新违规，{len(lower)} 处名单要收紧。规范见 {UI_SPEC} 和 '
              'docs/architecture.md；规则写在 scripts/check_design.py 开头。')
        return 1
    print(f'规范检查通过：名单上还有 {len(findings)} 处旧问题，没有新增。')
    return 0


if __name__ == '__main__':
    sys.exit(main())
