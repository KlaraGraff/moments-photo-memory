#!/usr/bin/env python3
"""Cancel manual Mac runs that only repeat a check already on its way.

The Macs are the bottleneck (12-04: GitHub gave this repository one or two
Macs at a time while 10-19 Mac jobs waited, and the owner's Mac runs one job
at a time for several repositories). That day 75 of 78 manual runs on thread
branches tested the same commit as that branch's pull request run, mostly to
race the queue on the other runner, and used about 45% of all Mac minutes.

This runs on Linux (.github/workflows/mac-twin-guard.yml) whenever a run of
macos.yml or ui-tests.yml is requested. A *plain* manual run is one on a
branch other than main without special inputs (macos.yml: no timing counts;
ui-tests.yml: suite "smoke" without only_testing); the workflows mark it
"[plain]" in the run name, plus "(runner X)" when a runner was named. Rules:

- a ready pull request's run is requested: its plain manual twins (same
  workflow, same commit) that have not started on a Mac are cancelled;
- a plain manual run is requested and has not started: it is cancelled when
  that commit's ready pull request run is waiting or running, when an older
  plain twin is, or (only when no runner was named, and for ui-tests.yml only
  a passing plain run counts, as pull requests run the core list) when the
  same check already passed on that commit.

For ui-tests.yml a plain manual run is the whole suite, more than a pull
request's core list; it still yields while the pull request run is active,
because a pull request gets the whole suite on its own when it is high-risk
and otherwise in main's batch. Run it after the pull request run ends if it
is really wanted, or pick tests with only_testing.

Draft pull requests (their Mac jobs are skipped), main, re-runs (attempt 2+),
timing, probe and only_testing runs, and twins already on a Mac are never
touched. Any API error leaves everything running (the guard fails open).

Usage: mac_twin_guard.py <run id> [--dry-run]   (needs gh; GH_TOKEN in CI)
"""
import json, os, subprocess, sys

ACTIVE = {'queued', 'in_progress', 'waiting', 'requested', 'pending'}
PLAIN = '[plain]'


def is_plain(run):
    return (run['event'] == 'workflow_dispatch' and run.get('head_branch') != 'main'
            and PLAIN in (run.get('display_title') or ''))


def decide(run, others, started, workflow_file, ready=lambda r: True):
    """Return (ids to cancel, reasons). `others`: the workflow's other runs
    for the same commit; `started(r)`: whether r's Mac job has started;
    `ready(r)`: whether pull request run r belongs to a ready (non-draft)
    pull request."""
    if run.get('head_branch') == 'main' or run.get('run_attempt', 1) > 1:
        return [], []
    active = [r for r in others if r['status'] in ACTIVE]
    if run['event'] == 'pull_request':
        if not ready(run):
            return [], []
        twins = [r for r in active if is_plain(r) and not started(r)]
        return ([r['id'] for r in twins],
                [f"run {r['id']}: a manual twin of this pull request run (same commit), not started yet" for r in twins])
    if not is_plain(run):
        return [], []
    reason = None
    pr = [r for r in active if r['event'] == 'pull_request' and ready(r)]
    older = [r for r in active if is_plain(r) and r['created_at'] < run['created_at']]
    green = [r for r in others if r['status'] == 'completed' and r['conclusion'] == 'success'
             and (workflow_file == 'macos.yml' or is_plain(r))]
    if pr:
        reason = f"the pull request run {pr[0]['id']} checks the same commit"
    elif older:
        reason = f"the manual run {older[0]['id']} already checks the same commit"
    elif green and '(runner ' not in (run.get('display_title') or ''):
        reason = f"run {green[0]['id']} already passed on the same commit"
    if reason is None or started(run):
        return [], []
    return [run['id']], [reason]


class GitHub:
    def __init__(self, repo, dry):
        self.repo, self.dry = repo, dry
        self._drafts = {}

    def api(self, path, method='GET'):
        out = subprocess.run(['gh', 'api', '-X', method, f'repos/{self.repo}/{path}'],
                             capture_output=True, text=True, check=True).stdout
        return json.loads(out) if out.strip() else {}

    def started(self, run):
        jobs = self.api(f"actions/runs/{run['id']}/jobs?per_page=50").get('jobs', [])
        mac = [j for j in jobs if not any(l.startswith('ubuntu') for l in j.get('labels', []))]
        return any(j['status'] != 'queued' and j.get('conclusion') != 'skipped' for j in mac)

    def ready(self, run):
        prs = run.get('pull_requests') or []
        if not prs:
            return False
        if prs[0]['number'] not in self._drafts:
            self._drafts[prs[0]['number']] = bool(self.api(f"pulls/{prs[0]['number']}").get('draft'))
        return not self._drafts[prs[0]['number']]

    def cancel(self, run_id):
        if not self.dry:
            try:
                self.api(f'actions/runs/{run_id}/cancel', 'POST')
            except subprocess.CalledProcessError as e:
                # It may have finished or been cancelled meanwhile.
                print(f'could not cancel {run_id}: {e.stderr.strip()}')


def main(argv=None, hub=None):
    argv = sys.argv[1:] if argv is None else argv
    run_id = next(a for a in argv if not a.startswith('--'))
    repo = os.environ.get('GITHUB_REPOSITORY', 'KlaraGraff/moments-photo-memory')
    hub = hub or GitHub(repo, '--dry-run' in argv)
    try:
        run = hub.api(f'actions/runs/{run_id}')
        workflow_file = run['path'].split('/')[-1].split('@')[0]
        data = hub.api(f"actions/workflows/{run['workflow_id']}/runs?head_sha={run['head_sha']}&per_page=100")
        others = [r for r in data.get('workflow_runs', []) if r['id'] != run['id']]
        cancel, reasons = decide(run, others, hub.started, workflow_file, hub.ready)
    except (subprocess.CalledProcessError, OSError, KeyError, TypeError, ValueError) as e:
        # Fail open: a red guard would show on main's latest commit.
        print(f'twin guard could not read run {run_id}, leaving everything running: {e}')
        return []
    lines = [f"{run['name']} run {run['id']} ({run['event']} on {run['head_branch']}, {run['head_sha'][:7]}):"]
    lines += [f'- cancel: {r}' for r in reasons] or ['- no twin to cancel']
    print('\n'.join(lines))
    summary = os.environ.get('GITHUB_STEP_SUMMARY')
    if summary:
        with open(summary, 'a') as f:
            f.write('\n'.join(lines) + '\n')
    for i in cancel:
        hub.cancel(i)
    return cancel


if __name__ == '__main__':
    main()
