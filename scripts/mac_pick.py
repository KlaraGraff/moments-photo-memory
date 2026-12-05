#!/usr/bin/env python3
"""Send Mac jobs to the owner's Mac while it is reachable, and to GitHub's
Macs while it is not (maple, 12-05: "如果本机连接不上了，就把测试都改到
github 的云端上执行").

UI tests (the window lane) also go to GitHub's Macs for two hours after a
UI run on the Mac found its screen silent (locked or asleep,
scripts/ui_screen_watch.py).

Reachable means the newest finished heartbeat (mac-heartbeat.yml, a
few-second job on the Mac that downloads 256 KB from the host every job's
"Set up job" uses) passed less than 40 minutes ago, and no heartbeat has
waited for the Mac 20 minutes or more. When the newest heartbeat is older
(GitHub fires the 15-minute schedule rarely), the pick asks for one and
waits up to 4 minutes for it. A Mac busy with one of
this repository's own jobs counts as reachable either way.

  mac_pick.py pick --lane build|window   writes runs-on and self to $GITHUB_OUTPUT
      (env: FORK=true|false, MANUAL=<runner input>, SWITCH=<MAC_RUNNER or
      MAC_UI_RUNNER>, ALLOW_IMAGE=true|false)
  mac_pick.py rescue                     while the Mac is unreachable, cancels
      runs whose Mac job has waited 20 minutes and runs them again, so their
      pick job sends them to GitHub's Macs; also runs again a UI run that a
      silent screen stopped in the last hour

Needs GH_TOKEN (actions: write, to ask for a heartbeat) and GITHUB_REPOSITORY.
"""
import json, os, re, sys, time, urllib.request
from datetime import datetime, timezone

RUNNER_PREFIX = 'OAMacBook-Pro-moments-photo-memory'
LANE_LABEL = 'moments-photo-memory-mac-'
HEARTBEAT = 'mac-heartbeat.yml'
FRESH_MINUTES = 40
WAIT_MINUTES = 20
HOSTED = '"macos-latest"'
UI_WORKFLOW = 'ui-tests.yml'
HEARTBEAT_REF = 'main'
REFRESH_SECONDS = 240
SCREEN_STEP = "Check that the Mac's screen answered UI tests"
SCREEN_PAUSE_MINUTES = 120


def labels(lane):
    return json.dumps(['self-hosted', 'macOS', 'ARM64', LANE_LABEL + lane])


class GitHub:
    def __init__(self):
        self.repo = os.environ['GITHUB_REPOSITORY']
        self.base = os.environ.get('GITHUB_API_URL', 'https://api.github.com')
        self.token = os.environ['GH_TOKEN']

    def call(self, path, method='GET', data=None):
        req = urllib.request.Request(f'{self.base}/repos/{self.repo}/{path}', method=method,
                                     data=None if data is None else json.dumps(data).encode(), headers={
            'Authorization': f'Bearer {self.token}', 'Accept': 'application/vnd.github+json'})
        with urllib.request.urlopen(req, timeout=30) as r:
            body = r.read()
        return json.loads(body) if body else {}

    def get(self, path):
        return self.call(path)

    def post(self, path, data=None):
        return self.call(path, 'POST', data)


def minutes_since(stamp, now):
    return (now - datetime.fromisoformat(stamp.replace('Z', '+00:00'))).total_seconds() / 60


def busy_with_our_job(hub):
    """True when one of this repository's jobs is running on the Mac now."""
    for run in hub.get('actions/runs?status=in_progress&per_page=30').get('workflow_runs', []):
        for job in hub.get(f"actions/runs/{run['id']}/jobs?per_page=100").get('jobs', []):
            if job['status'] == 'in_progress' and (job.get('runner_name') or '').startswith(RUNNER_PREFIX):
                return True
    return False


def heartbeat_verdict(hub, now=None):
    """(reachable, reason, stale): stale when only an old or missing
    heartbeat stands in the way, so a fresh one could settle it."""
    now = now or datetime.now(timezone.utc)
    runs = hub.get(f'actions/workflows/{HEARTBEAT}/runs?per_page=20').get('workflow_runs', [])
    waiting = [r for r in runs if r['status'] != 'completed']
    finished = [r for r in runs if r['status'] == 'completed' and r.get('conclusion') not in ('cancelled', 'skipped')]
    longest = max((minutes_since(r['created_at'], now) for r in waiting), default=0)
    if longest >= WAIT_MINUTES:
        return False, f'a heartbeat has waited {longest:.0f} minutes for the Mac', False
    if not finished:
        return False, 'no finished heartbeat yet', True
    last = finished[0]
    age = minutes_since(last['updated_at'], now)
    if age > FRESH_MINUTES:
        return False, f'the newest heartbeat finished {age:.0f} minutes ago', True
    if last['conclusion'] != 'success':
        return False, f"the newest heartbeat ended in {last['conclusion']} {age:.0f} minutes ago", False
    steps = [s for j in hub.get(f"actions/runs/{last['id']}/jobs").get('jobs', [])
             for s in j.get('steps', []) if s['name'] == 'Fast enough for jobs']
    if not steps or steps[0].get('conclusion') != 'success':
        return False, f'the newest heartbeat, {age:.0f} minutes ago, downloaded too slowly', False
    return True, f'its heartbeat passed {age:.0f} minutes ago', False


def mac_state(hub, now=None, sleep=time.sleep, refresh=True):
    """(reachable, reason). GitHub runs scheduled heartbeats rarely (12-05:
    none in five hours), so an old or missing heartbeat is settled by asking
    for one now and waiting up to REFRESH_SECONDS for it."""
    up, reason, stale = heartbeat_verdict(hub, now)
    if not up and stale and refresh:
        runs = hub.get(f'actions/workflows/{HEARTBEAT}/runs?per_page=5').get('workflow_runs', [])
        if not any(r['status'] != 'completed' for r in runs):
            hub.post(f'actions/workflows/{HEARTBEAT}/dispatches', {'ref': HEARTBEAT_REF})
        for _ in range(REFRESH_SECONDS // 10):
            sleep(10)
            up, reason, stale = heartbeat_verdict(hub)
            if up or not stale:
                break
        else:
            reason = f'a fresh heartbeat did not finish within {REFRESH_SECONDS // 60} minutes ({reason})'
    if up:
        return True, reason
    if busy_with_our_job(hub):
        return True, f'one of our jobs is running there ({reason})'
    return False, reason


def screen_silent(hub, now=None):
    """A reason when the newest UI job on the Mac found its screen silent
    (locked or asleep, scripts/ui_screen_watch.py) less than two hours ago;
    else None. After two hours UI tests try the Mac again."""
    now = now or datetime.now(timezone.utc)
    newest = None
    for run in hub.get(f'actions/workflows/{UI_WORKFLOW}/runs?per_page=10').get('workflow_runs', []):
        for job in hub.get(f"actions/runs/{run['id']}/jobs?per_page=100").get('jobs', []):
            if not (job.get('runner_name') or '').startswith(RUNNER_PREFIX) or not job.get('completed_at'):
                continue
            for step in job.get('steps', []):
                if step['name'] == SCREEN_STEP and step.get('conclusion') in ('success', 'failure'):
                    if newest is None or job['completed_at'] > newest[0]:
                        newest = (job['completed_at'], step['conclusion'])
    if newest and newest[1] == 'failure':
        age = minutes_since(newest[0], now)
        if age < SCREEN_PAUSE_MINUTES:
            return f"the Mac's screen did not answer UI tests {age:.0f} minutes ago"
    return None


def pick(lane, env, hub, out, sleep=time.sleep):
    def choose(runs_on, self_, reason):
        where = "the owner's Mac" if self_ else runs_on.strip('"')
        print(f'PICK {where}: {reason}')
        out.write(f'runs-on={runs_on}\nself={str(self_).lower()}\n')
        summary = env.get('GITHUB_STEP_SUMMARY')
        if summary:
            with open(summary, 'a') as f:
                f.write(f'Mac for this run: {where} ({reason})\n')
        return 0

    manual, switch = env.get('MANUAL', ''), env.get('SWITCH', '')
    if env.get('FORK') == 'true':
        return choose(HOSTED, False, "a fork's pull request never goes to the owner's Mac")
    if manual == 'self':
        return choose(labels(lane), True, 'the manual run asked for it')
    if manual == 'hosted':
        return choose(HOSTED, False, 'the manual run asked for a GitHub Mac')
    if manual:
        if env.get('ALLOW_IMAGE') == 'true' and re.fullmatch(r'macos-[a-z0-9.-]+', manual):
            return choose(json.dumps(manual), False, 'the manual run asked for this image')
        print(f'::error::Unknown runner input: {manual}')
        return 1
    if switch == 'hosted':
        return choose(HOSTED, False, 'maple set the switch to "hosted"')
    try:
        up, reason = mac_state(hub, sleep=sleep)
        if up and lane == 'window':
            silent = screen_silent(hub)
            if silent:
                up, reason = False, silent
    except Exception as e:  # an unreadable API never strands a job
        up, reason = False, f'the heartbeat could not be read ({e})'
    return choose(labels(lane), True, reason) if up else choose(HOSTED, False, reason)


def stuck_runs(hub, now=None):
    """Runs (not heartbeats) with a Mac job that has waited WAIT_MINUTES."""
    now = now or datetime.now(timezone.utc)
    found = []
    for status in ('queued', 'in_progress'):
        for run in hub.get(f'actions/runs?status={status}&per_page=50').get('workflow_runs', []):
            if run.get('path', '').endswith(HEARTBEAT) or run.get('run_attempt', 1) >= 3:
                continue
            for job in hub.get(f"actions/runs/{run['id']}/jobs?per_page=100").get('jobs', []):
                if (job['status'] == 'queued' and any(l.startswith(LANE_LABEL) for l in job.get('labels', []))
                        and minutes_since(job['created_at'], now) >= WAIT_MINUTES):
                    found.append(run)
                    break
    return found


def silent_screen_runs(hub, now=None):
    """The newest UI run per branch and event, finished in the last hour,
    whose Mac job stopped because the screen was silent."""
    now = now or datetime.now(timezone.utc)
    found, seen = [], set()
    for run in hub.get(f'actions/workflows/{UI_WORKFLOW}/runs?per_page=20').get('workflow_runs', []):
        key = (run.get('event'), run.get('head_branch'))
        if key in seen:
            continue
        seen.add(key)
        if (run['status'] != 'completed' or run.get('conclusion') != 'failure' or run.get('run_attempt', 1) >= 3
                or minutes_since(run['updated_at'], now) > 60):
            continue
        jobs = hub.get(f"actions/runs/{run['id']}/jobs?per_page=100").get('jobs', [])
        if any(st['name'] == SCREEN_STEP and st.get('conclusion') == 'failure' for j in jobs for st in j.get('steps', [])):
            found.append(run)
    return found


def rescue(hub, sleep=time.sleep):
    # UI runs stopped by a silent screen run again; their pick now chooses
    # GitHub's Macs (see screen_silent).
    for run in silent_screen_runs(hub):
        print(f"Running UI run {run['id']} ({run.get('head_branch')}) again on GitHub's Macs: the Mac's screen was silent")
        hub.post(f"actions/runs/{run['id']}/rerun")
    up, reason = mac_state(hub, sleep=sleep)
    print(f"The owner's Mac is {'reachable' if up else 'unreachable'}: {reason}")
    if up:
        return 0
    for run in stuck_runs(hub):
        print(f"Moving run {run['id']} ({run['name']}, {run.get('head_branch')}) to GitHub's Macs")
        hub.post(f"actions/runs/{run['id']}/cancel")
        for _ in range(36):
            sleep(5)
            if hub.get(f"actions/runs/{run['id']}")['status'] == 'completed':
                hub.post(f"actions/runs/{run['id']}/rerun")
                break
        else:
            print(f"::warning::Run {run['id']} did not finish cancelling; the next rescue tries again")
    return 0


def main(argv):
    hub = GitHub()
    if argv[1:2] == ['pick'] and len(argv) == 4 and argv[2] == '--lane' and argv[3] in ('build', 'window'):
        with open(os.environ['GITHUB_OUTPUT'], 'a') as out:
            return pick(argv[3], os.environ, hub, out)
    if argv[1:] == ['rescue']:
        return rescue(hub)
    print(__doc__)
    return 2


if __name__ == '__main__':
    sys.exit(main(sys.argv))
