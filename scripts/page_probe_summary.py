"""Turn PageProbe reports into a short table, or compare two of them.

Usage:
  python3 scripts/page_probe_summary.py REPORT [--markdown]
  python3 scripts/page_probe_summary.py --compare BEFORE AFTER [--markdown]
  python3 scripts/page_probe_summary.py --runs REPORT... [--markdown]
  python3 scripts/page_probe_summary.py --before REPORT... --after REPORT... [--markdown]

--runs gives, per phase, the median of several runs of the same build with
the lowest and highest in brackets, then the named main-thread jobs of the
import phases (their longest single run, median over the runs). --before and
--after compare those medians: one run varies too much to judge a change of
less than about 100 ms.

REPORT is page-report.txt, or a CI job log that contains its lines (the log's
timestamps are ignored). Times are seconds from the click to that point:
  shell    the page's frame appeared
  content  its first useful content was ready
  settled  the main thread went quiet (the end of the last stretch of 50 ms
           or more before a quiet 1.5 s); "timed out" means it never did
           within the probe's limit for that phase
  longest  the longest single main-thread stretch, what feels like a freeze
  stalls   stretches over 100 ms
  busy     main-thread time spent during the phase
"""
from pathlib import Path
import argparse
import re
import sys

LINE = re.compile(
    r'page report \((?P<phase>.+?)\): '
    r'selection-to-shell (?P<shell>[\d.]+ s|not observed), '
    r'first-content (?P<content>[\d.]+ s|not observed), '
    r'first-thumbnail (?P<thumbnail>[\d.]+ s|not observed), '
    r'fully-settled (?P<settled>[\d.]+) s(?P<timed> \(timed out\))?, '
    r'cancellation-observed (?:yes|no), '
    r'longest stall (?P<longest>\d+) ms, '
    r'stalls>100ms (?P<stalls>\d+), '
    r'main busy (?P<busy>[\d.]+) s, '
    r'memory (?P<memory>\d+) MB'
)
IMPORT = re.compile(r'(imported \d+ .*)$')
TALLY = re.compile(
    r'tally \((?P<phase>.+?)\): (?P<key>.+) x(?P<count>\d+), (?P<total>\d+) ms(?:, longest (?P<longest>\d+) ms)?$'
)
STALL = re.compile(
    r'#(?P<rank>\d+) (?P<length>\d+) ms \(with screen commit (?P<commit>\d+) ms\), '
    r'(?P<at>-?[\d.]+) s into the phase: (?P<jobs>.*)$'
)
# The phases whose named jobs a multi-run summary lists.
JOB_PHASES = ('first import', 'after import (faces, bursts, place names)', 'open a large library',
              'folder import', 'faces and bursts after folder import')


def seconds(value):
    return None if value == 'not observed' else float(value.split()[0])


def parse_details(text):
    """The tallies of each phase ({phase: {key: (count, total ms, longest ms
    or None)}}) and its long stalls ({phase: [(ms, ms with commit, jobs)]}).
    Long-stall lines follow their phase's report line."""
    tallies, stalls = {}, {}
    phase = None
    for line in text.splitlines():
        match = LINE.search(line)
        if match:
            phase = match['phase']
            continue
        found = TALLY.search(line)
        if found:
            longest = found['longest']
            tallies.setdefault(found['phase'], {})[found['key']] = (
                int(found['count']), int(found['total']), int(longest) if longest is not None else None)
            continue
        found = STALL.search(line)
        if found and phase is not None:
            stalls.setdefault(phase, []).append((int(found['length']), int(found['commit']), found['jobs']))
    return tallies, stalls


def parse(text):
    rows, notes = [], []
    for line in text.splitlines():
        match = LINE.search(line)
        if match:
            rows.append({
                'phase': match['phase'],
                'shell': seconds(match['shell']),
                'content': seconds(match['content']),
                'settled': float(match['settled']),
                'timed_out': bool(match['timed']),
                'longest': int(match['longest']),
                'stalls': int(match['stalls']),
                'busy': float(match['busy']),
                'memory': int(match['memory']),
            })
            continue
        found = IMPORT.search(line)
        if found and found[1] not in notes:
            notes.append(found[1])
    return rows, notes


def fmt(value, unit='s'):
    if value is None:
        return '–'
    if unit == 'ms':
        return f'{value} ms'
    return f'{value:.2f} s'


def settled(row):
    return fmt(row['settled']) + (' (timed out)' if row['timed_out'] else '')


COLUMNS = ['phase', 'shell', 'content', 'settled', 'longest', 'stalls >100 ms', 'main busy', 'memory']


def cells(row):
    return [row['phase'], fmt(row['shell']), fmt(row['content']), settled(row), fmt(row['longest'], 'ms'),
            str(row['stalls']), fmt(row['busy']), f"{row['memory']} MB"]


def change(before, after, key, unit='s'):
    if before is None or after is None:
        return '–'
    old, new = before.get(key), after.get(key)
    if old is None or new is None:
        return f'{fmt(old, unit)} → {fmt(new, unit)}'
    text = f'{fmt(old, unit)} → {fmt(new, unit)}'
    if key == 'settled':
        text = f"{settled(before)} → {settled(after)}"
    return text


COMPARE_COLUMNS = ['phase', 'content', 'settled', 'longest', 'stalls >100 ms', 'main busy']


def compare_cells(phase, before, after):
    stalls = '–' if before is None or after is None else f"{before['stalls']} → {after['stalls']}"
    return [phase, change(before, after, 'content'), change(before, after, 'settled'),
            change(before, after, 'longest', 'ms'), stalls, change(before, after, 'busy')]


def table(header, body, markdown):
    if markdown:
        lines = ['| ' + ' | '.join(header) + ' |', '|' + '---|' * len(header)]
        lines += ['| ' + ' | '.join(row) + ' |' for row in body]
        return '\n'.join(lines)
    widths = [max(len(str(row[i])) for row in [header] + body) for i in range(len(header))]
    return '\n'.join('  '.join(str(cell).ljust(width) for cell, width in zip(row, widths)).rstrip()
                     for row in [header] + body)


def summary(text, markdown=False):
    rows, notes = parse(text)
    if not rows:
        return 'no page report lines found'
    out = table(COLUMNS, [cells(row) for row in rows], markdown)
    if notes:
        out = '\n'.join(notes) + '\n\n' + out
    slow = [row['phase'] for row in rows if row['timed_out']]
    if slow:
        out += '\n\ntimed out (never settled within the phase limit): ' + ', '.join(slow)
    return out


STORE = re.compile(r'^page probe: .*?, store (?P<store>on disk|in memory)', re.MULTILINE)


def store_kind(text):
    """'on disk' or 'in memory' from a report's header; reports from before
    the header named it ran in memory."""
    match = STORE.search(text)
    return match.group('store') if match else 'in memory'


def store_warning(before_texts, after_texts):
    """A line saying the two sides ran on different stores, or ''."""
    before = sorted({store_kind(text) for text in before_texts})
    after = sorted({store_kind(text) for text in after_texts})
    if before == after:
        return ''
    return (f"warning: the store differs (before: {', '.join(before)}; after: {', '.join(after)}), "
            'so import and page numbers are not comparable\n\n')


def compare(before_text, after_text, markdown=False):
    before, _ = parse(before_text)
    after, _ = parse(after_text)
    if not before or not after:
        return 'no page report lines found in ' + ('the first report' if not before else 'the second report')
    by_before = {row['phase']: row for row in before}
    by_after = {row['phase']: row for row in after}
    phases = [row['phase'] for row in before] + [row['phase'] for row in after if row['phase'] not in by_before]
    return store_warning([before_text], [after_text]) + table(
        COMPARE_COLUMNS, [compare_cells(phase, by_before.get(phase), by_after.get(phase)) for phase in phases], markdown)


def median(values):
    ordered = sorted(values)
    middle = len(ordered) // 2
    if len(ordered) % 2:
        return ordered[middle]
    return (ordered[middle - 1] + ordered[middle]) / 2


def spread(values, unit):
    """'466 ms (441–554)' or '0.21 s (0.20–0.25)': the median, then the range."""
    values = [value for value in values if value is not None]
    if not values:
        return '–'
    if unit == 'ms':
        text = f'{median(values):.0f} ms'
        if len(values) > 1:
            text += f' ({min(values):.0f}–{max(values):.0f})'
        return text
    text = f'{median(values):.2f} s'
    if len(values) > 1:
        text += f' ({min(values):.2f}–{max(values):.2f})'
    return text


def runs_by_phase(texts):
    """{phase: [row of run 1, row of run 2, ...]} in the order phases appear."""
    phases = {}
    for text in texts:
        rows, _ = parse(text)
        for row in rows:
            phases.setdefault(row['phase'], []).append(row)
    return phases


def job_longest(texts, phase):
    """{job: [its longest run in report 1, report 2, ...]} for one phase."""
    jobs = {}
    for index, text in enumerate(texts):
        tallies, _ = parse_details(text)
        for key, (_, _, longest) in tallies.get(phase, {}).items():
            if longest is None:
                continue
            jobs.setdefault(key, [None] * len(texts))[index] = longest
    return jobs


RUN_COLUMNS = ['phase', 'runs', 'content', 'settled', 'longest', 'stalls >100 ms', 'main busy']


def runs_cells(phase, rows):
    stalls = [row['stalls'] for row in rows]
    return [phase, str(len(rows)), spread([row['content'] for row in rows], 's'),
            spread([row['settled'] for row in rows], 's'), spread([row['longest'] for row in rows], 'ms'),
            f'{median(stalls):.0f} ({min(stalls)}–{max(stalls)})' if len(rows) > 1 else str(stalls[0]),
            spread([row['busy'] for row in rows], 's')]


def runs(texts, markdown=False):
    phases = runs_by_phase(texts)
    if not phases:
        return 'no page report lines found'
    out = table(RUN_COLUMNS, [runs_cells(phase, rows) for phase, rows in phases.items()], markdown)
    for phase in JOB_PHASES:
        jobs = job_longest(texts, phase)
        if not jobs:
            continue
        ranked = sorted(jobs.items(), key=lambda item: -median([v for v in item[1] if v is not None] or [0]))
        body = [[key, spread(values, 'ms')] for key, values in ranked[:20]]
        out += f'\n\njobs in "{phase}", longest single run:\n' + table(['job', 'longest'], body, markdown)
    return out


def compare_runs(before_texts, after_texts, markdown=False):
    before, after = runs_by_phase(before_texts), runs_by_phase(after_texts)
    if not before or not after:
        return 'no page report lines found in ' + ('the reports before' if not before else 'the reports after')
    phases = list(before) + [phase for phase in after if phase not in before]
    header = ['phase', 'runs', 'content', 'longest', 'stalls >100 ms', 'main busy']

    def pair(phase, key, unit):
        old = [row[key] for row in before.get(phase, [])]
        new = [row[key] for row in after.get(phase, [])]
        return f'{spread(old, unit)} → {spread(new, unit)}'

    body = []
    for phase in phases:
        old, new = before.get(phase, []), after.get(phase, [])
        stalls = (f"{median([r['stalls'] for r in old]):.0f} → {median([r['stalls'] for r in new]):.0f}"
                  if old and new else '–')
        body.append([phase, f'{len(old)} → {len(new)}', pair(phase, 'content', 's'), pair(phase, 'longest', 'ms'),
                     stalls, pair(phase, 'busy', 's')])
    out = store_warning(before_texts, after_texts) + table(header, body, markdown)
    for phase in JOB_PHASES:
        old, new = job_longest(before_texts, phase), job_longest(after_texts, phase)
        if not old and not new:
            continue
        keys = list(old) + [key for key in new if key not in old]
        keys.sort(key=lambda key: -median([v for v in old.get(key, []) + new.get(key, []) if v is not None] or [0]))
        rows = [[key, f"{spread(old.get(key, []), 'ms')} → {spread(new.get(key, []), 'ms')}"] for key in keys[:20]]
        out += f'\n\njobs in "{phase}", longest single run:\n' + table(['job', 'longest'], rows, markdown)
    return out


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('report', nargs='?')
    parser.add_argument('--compare', nargs=2, metavar=('BEFORE', 'AFTER'))
    parser.add_argument('--runs', nargs='+', metavar='REPORT')
    parser.add_argument('--before', nargs='+', metavar='REPORT')
    parser.add_argument('--after', nargs='+', metavar='REPORT')
    parser.add_argument('--markdown', action='store_true')
    args = parser.parse_args(argv)

    def read(names):
        return [Path(name).read_text(errors='replace') for name in names]

    if args.before or args.after:
        if not (args.before and args.after):
            parser.error('--before and --after go together')
        print(compare_runs(read(args.before), read(args.after), args.markdown))
    elif args.runs:
        print(runs(read(args.runs), args.markdown))
    elif args.compare:
        before, after = (Path(name).read_text(errors='replace') for name in args.compare)
        print(compare(before, after, args.markdown))
    elif args.report:
        print(summary(Path(args.report).read_text(errors='replace'), args.markdown))
    else:
        parser.error('give a report, or --compare BEFORE AFTER')
    return 0


if __name__ == '__main__':
    sys.exit(main())
