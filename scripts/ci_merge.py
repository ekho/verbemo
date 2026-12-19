"""Plan read-only PR integration tests and verify their receipts before release."""
import json
import os
import subprocess
import sys
import time

from ci_changes import event_paths, select_checks


def git(*args):
    return subprocess.check_output(['git', *args], text=True).strip()


def api(path):
    return json.loads(subprocess.check_output(['gh', 'api', f"repos/{os.environ['GITHUB_REPOSITORY']}/{path}"]))


def areas(paths):
    result = set()
    for path in paths:
        if path.startswith(('Sources/verbemo/Audio/', 'Sources/verbemo/Transcription/',
                            'Sources/verbemo/RecordingSession.', 'Sources/verbemo/Import/')):
            result.add('audio')
        elif path.startswith(('Sources/verbemo/UI/Appearance', 'Sources/verbemo/UI/Theme')):
            result.add('appearance')
        elif path.startswith('landing/'):
            result.add('landing')
        else:
            result.update(key for key, enabled in select_checks([path]).items() if enabled)
    # General app changes may affect either specialized area.
    if 'macos_test' in result:
        result.update(('audio', 'appearance'))
    if 'scripts' in result:
        result.add('landing')
    return result


def verified(event):
    before, after = event['before'], event['after']
    if event.get('forced') or git('rev-parse', after + '^1') != before:
        return False
    matches = [p for p in api(f'commits/{after}/pulls')
               if p['merged_at'] and p['base']['ref'] == 'master'
               and p['merge_commit_sha'] == after]
    if len(matches) != 1:
        return False
    pr = matches[0]
    head = pr['head']['sha']
    status = next((s for s in api(f'commits/{head}/status')['statuses']
                   if s['context'] == 'Verbemo integration'), None)
    if not status or status['state'] != 'success':
        return False
    tree = git('rev-parse', after + '^{tree}')
    if status['description'] != f"PR {pr['number']} tree {tree}":
        return False
    run_id = status['target_url'].split('/')[-1]
    if not run_id.isdecimal():
        return False
    run = api(f'actions/runs/{run_id}')
    return (run['html_url'] == status['target_url'] and run['conclusion'] == 'success'
            and ((run['path'] == '.github/workflows/ci.yml' and run['event'] == 'pull_request'
                  and run['head_sha'] == head)
                 or (run['path'] == '.github/workflows/recheck.yml' and run['event'] == 'push'
                     and run['head_branch'] == 'master')))


def plan(event):
    try:
        changed = areas(event_paths('push', event))
    except subprocess.CalledProcessError:
        changed = None
    if changed == set():
        return []
    matrix = []
    page = 1
    while True:
        pulls = api(f'pulls?state=open&base=master&per_page=100&page={page}')
        for pr in pulls:
            # Never auto-run code from forks outside pull_request approval controls.
            if (pr['head']['repo'] or {}).get('full_name') != os.environ['GITHUB_REPOSITORY']:
                continue
            number, head = pr['number'], pr['head']['sha']
            git('fetch', 'origin', f'refs/pull/{number}/head')
            if git('rev-parse', 'FETCH_HEAD') != head:
                continue  # synchronize will test the newer revision
            paths = event_paths('pull_request', {'pull_request': pr})
            if changed is not None and not changed.intersection(areas(paths)):
                continue
            subprocess.run(['gh', 'api', f"repos/{os.environ['GITHUB_REPOSITORY']}/statuses/{head}",
                            '-f', 'context=Verbemo integration', '-f', 'state=pending',
                            '-f', f"description=Checking {os.environ['GITHUB_RUN_ID']}"], check=True, stdout=subprocess.DEVNULL)
            # A conflicting or stale merge ref must never produce a green receipt.
            for delay in (0, 2, 5, 10):
                time.sleep(delay)
                try:
                    git('fetch', 'origin', f'refs/pull/{number}/merge')
                    merge = git('rev-parse', 'FETCH_HEAD')
                    if git('show', '-s', '--format=%P', merge) == f"{pr['base']['sha']} {head}":
                        matrix.append(dict(number=number, head=head, merge=merge))
                        break
                except subprocess.CalledProcessError:
                    continue
            else:
                print(f'::warning::PR {number} has no current merge ref; leaving status pending')
        if len(pulls) < 100:
            return matrix
        page += 1


if __name__ == '__main__':
    with open(os.environ['GITHUB_EVENT_PATH']) as stream:
        event = json.load(stream)
    if sys.argv[1] == 'plan':
        result = json.dumps(plan(event))
    else:
        try:
            result = str(verified(event)).lower()
        except (subprocess.CalledProcessError, ValueError, KeyError, TypeError, AttributeError) as error:
            print(f'::warning::Cannot verify PR, running CI: {error}')
            result = 'false'
    with open(os.environ['GITHUB_OUTPUT'], 'a') as output:
        print(f'{sys.argv[1]}={result}', file=output)
