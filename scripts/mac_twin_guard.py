#!/usr/bin/env python3
"""Cancel manual Mac runs that only repeat a check already on its way.

The Macs are the bottleneck (12-04: GitHub gave this repository one or two
Macs at a time while 10-19 Mac jobs waited, and the owner's Mac runs one job
at a time for several repositories). That day 75 of 78 manual runs on thread
branches tested the same commit as that branch's pull request run, mostly to
race the queue on the other runner, and used about 45% of all Mac minutes.

This runs on Linux (.github/workflows/mac-twin-guard.yml) whenever a run of
macos.yml or ui-tests.yml is requested, and applies one rule: a *plain*
manual run on a branch other than main (macos.yml without timing inputs,
ui-tests.yml suite "smoke" without only_testing; the workflows mark it
"[plain]" in the run name) is a twin of any other run of the same workflow
for the same commit. Then:

- a pull request run is requested: its plain manual twins that have not yet
  started on a Mac are cancelled (the pull request run is the check);
- a plain manual run is requested: it is cancelled when that commit's pull
  request run is waiting or running, when an older plain twin is, or when
  the same check already passed for that commit (macos.yml: any passing run;
  ui-tests.yml: a passing plain run, as a pull request runs only the core
  list).

Never touched: main (its batches), re-runs (attempt 2+), timing, probe and
only_testing runs, and twins already running on a Mac.

Usage: mac_twin_guard.py <run id> [--dry-run]   (needs gh; GH_TOKEN in CI)
"""
import json, os, subprocess, sys

ACTIVE = {'queued', 'in_progress', 'waiting', 'requested', 'pending'}
PLAIN = '[plain]'


def is_plain(run):
    return (run['event'] == 'workflow_dispatch' and run.get('head_branch') != 'main'
            and PLAIN in (run.get('display_title') or ''))


def decide(run, others, started, workflow_file):
    """Return (ids to cancel, reasons). `others`: the workflow's other runs
    for the same commit; `started(r)`: whether r's Mac job has started."""
    if run.get('head_branch') == 'main' or run.get('run_attempt', 1) > 1:
        return [], []
    active = [r for r in others if r['status'] in ACTIVE]
    if run['event'] == 'pull_request':
        twins = [r for r in active if is_plain(r) and not started(r)]
        return ([r['id'] for r in twins],
                [f"run {r['id']}: a manual twin of this pull request run (same commit), not started yet" for r in twins])
    if not is_plain(run):
        return [], []
    pr = [r for r in active if r['event'] == 'pull_request']
    if pr:
        return [run['id']], [f"the pull request run {pr[0]['id']} checks the same commit"]
    older = [r for r in active if is_plain(r) and r['created_at'] < run['created_at']]
    if older:
        return [run['id']], [f"the manual run {older[0]['id']} already checks the same commit"]
    green = [r for r in others if r['status'] == 'completed' and r['conclusion'] == 'success'
             and (workflow_file == 'macos.yml' or is_plain(r))]
    if green:
        return [run['id']], [f"run {green[0]['id']} already passed on the same commit"]
    return [], []


class GitHub:
    def __init__(self, repo, dry):
        self.repo, self.dry = repo, dry

    def api(self, path, method='GET'):
        out = subprocess.run(['gh', 'api', '-X', method, f'repos/{self.repo}/{path}'],
                             capture_output=True, text=True, check=True).stdout
        return json.loads(out) if out.strip() else {}

    def started(self, run):
        jobs = self.api(f"actions/runs/{run['id']}/jobs?per_page=50").get('jobs', [])
        mac = [j for j in jobs if not any(l.startswith('ubuntu') for l in j.get('labels', []))]
        return any(j['status'] != 'queued' and j.get('conclusion') != 'skipped' for j in mac)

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
    run = hub.api(f'actions/runs/{run_id}')
    workflow_file = run['path'].split('/')[-1].split('@')[0]
    data = hub.api(f"actions/workflows/{run['workflow_id']}/runs?head_sha={run['head_sha']}&per_page=100")
    others = [r for r in data.get('workflow_runs', []) if r['id'] != run['id']]
    cancel, reasons = decide(run, others, hub.started, workflow_file)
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
