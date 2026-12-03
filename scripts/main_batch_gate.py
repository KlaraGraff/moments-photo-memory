#!/usr/bin/env python3
"""Decide whether main's batched Mac checks are due, and start them.

main no longer runs the Mac workflows on every merge. This runs hourly on
Linux (.github/workflows/main-batch.yml): it counts the merges on main since
the last batch and starts macos.yml and ui-tests.yml (whole suite) on main
when 3 or more merges touch the app, or when the oldest waiting one is 3
hours old. A started batch is marked with the commit status
"batch-checks/started" on the commit it ran on; that mark is where the next
count begins.

Usage: main_batch_gate.py [--dry-run] [--force]   (needs gh and GH_TOKEN)
"""
import json, os, re, subprocess, sys
from datetime import datetime, timezone

REPO = os.environ.get('GITHUB_REPOSITORY', 'KlaraGraff/moments-photo-memory')
CONTEXT = 'batch-checks/started'
MIN_MERGES = 3
MAX_WAIT_HOURS = 3
LOOKBACK = 50
# Files the Mac workflows depend on: everything except Markdown and docs/
# (the same split the workflows' own path filters use).
MAC_SKIP = re.compile(r'(\.md$|^docs/)')


def gh(*args):
    return subprocess.run(['gh', *args], capture_output=True, text=True, check=True).stdout


def api(path):
    return json.loads(gh('api', path))


def touches_app(files):
    return any(not MAC_SKIP.search(f) for f in files)


def is_due(app_merges, waited_hours, force=False):
    return force or app_merges >= MIN_MERGES or (app_merges > 0 and waited_hours >= MAX_WAIT_HOURS)


def main():
    dry = '--dry-run' in sys.argv
    force = '--force' in sys.argv or os.environ.get('FORCE') == 'true'
    commits = api(f'repos/{REPO}/commits?sha=main&per_page={LOOKBACK}')
    pending = []
    for c in commits:
        statuses = api(f"repos/{REPO}/commits/{c['sha']}/statuses?per_page=100")
        if any(s['context'] == CONTEXT for s in statuses):
            break
        pending.append(c)
    head = commits[0]['sha']
    relevant = []
    for c in pending:
        files = [f['filename'] for f in api(f"repos/{REPO}/commits/{c['sha']}").get('files', [])]
        if touches_app(files):
            relevant.append(c)
    now = datetime.now(timezone.utc)
    oldest = min((datetime.fromisoformat(c['commit']['committer']['date'].replace('Z', '+00:00'))
                  for c in relevant), default=None)
    waited = (now - oldest).total_seconds() / 3600 if oldest else 0.0
    print(f'main {head[:7]}: {len(pending)} merges since the last batch, '
          f'{len(relevant)} touch the app, oldest waiting {waited:.1f} h')
    for c in pending:
        mark = '*' if c in relevant else ' '
        print(f"  {mark} {c['sha'][:7]} {c['commit']['message'].splitlines()[0][:72]}")
    due = is_due(len(relevant), waited, force)
    if not pending:
        print('nothing new on main')
        return 0
    if not due:
        print(f'not due: waiting for {MIN_MERGES} app merges or {MAX_WAIT_HOURS} h')
        return 0
    if relevant:
        print('starting macos.yml and ui-tests.yml (whole suite) on main')
        if not dry:
            gh('workflow', 'run', 'macos.yml', '--repo', REPO, '--ref', 'main')
            gh('workflow', 'run', 'ui-tests.yml', '--repo', REPO, '--ref', 'main', '-f', 'suite=smoke')
        desc = f'Mac batch started for {len(relevant)} app merge(s)'
    else:
        desc = 'Only docs changed since the last batch; no Mac run needed'
    print(desc)
    if not dry:
        gh('api', '-X', 'POST', f'repos/{REPO}/statuses/{head}', '-f', 'state=success',
           '-f', f'context={CONTEXT}', '-f', f'description={desc}')
    summary = os.environ.get('GITHUB_STEP_SUMMARY')
    if summary:
        with open(summary, 'a') as f:
            f.write(f'{desc} on `{head[:7]}`; merges since the last batch: {len(pending)}\n')
    return 0


if __name__ == '__main__':
    sys.exit(main())
