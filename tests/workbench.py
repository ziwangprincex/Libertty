"""Exercise the workbench CLI, WebKit bridge and actual PTYs in a private instance."""
from pathlib import Path
import json
import os
import subprocess
import sys
import tempfile
import time


def check(binary, root):
    env = {k: v for k, v in os.environ.items() if not k.startswith('LIBERTTY_')}
    env.update(HOME=str(root), CFFIXED_USER_HOME=str(root), XDG_CONFIG_HOME=str(root / 'config'),
               ZDOTDIR=str(root), LIBERTTY_CLIENT_ID='workbench', LIBERTTY_DATA_DIR=str(root / 'data'),
               LIBERTTY_STATE_FILE=str(root / 'layout.json'), LIBERTTY_DAEMON_SOCKET=str(root / 'd.sock'),
               LIBERTTY_DAEMON_LOG=str(root / 'd.log'))
    config = root / 'config/libertty/config'
    config.parent.mkdir(parents=True)
    config.write_text('auto-update = off\nwindow-save-state = always\n')

    def run(*args, code=0, timeout=30):
        result = subprocess.run([binary, *args], env=env, cwd=root, capture_output=True, text=True, timeout=timeout)
        assert result.returncode == code, (args, result.returncode, result.stdout[-2800:], result.stderr[-800:])
        return result.stdout

    package = root / 'demo'
    package.mkdir()
    manifest = {'id': 'test-panel', 'title': 'Test panel', 'permissions': ['list']}
    (package / 'manifest.json').write_text(json.dumps(manifest))
    (package / 'index.html').write_text('''<!doctype html><body><script>
    async function test() {
      await block.call('state.save', {text: 'saved'});
      const {text} = await block.call('state.load');
      const {sessions} = await block.call('list');
      let denied = false;
      try { await block.call('info'); } catch { denied = true; }
      if (denied && Array.isArray(sessions)) document.body.textContent = 'Bridge ' + text;
    }
    test().catch(e => document.body.textContent = e.message);
    </script>''')
    run('+block', 'install', str(package))
    run('+block', 'install', str(package), code=1)
    assert 'test-panel' in json.loads(run('+block', 'types', '--json'))['types']
    repo = root / 'test project'
    repo.mkdir()
    for args in [('init', '-q'), ('-c', 'user.name=Test', '-c', 'user.email=test@example.org', 'commit', '--allow-empty', '-qm', 'initial')]:
        subprocess.run(['git', *args], check=True, cwd=repo, env=env)
    plan = repo / 'team.json'
    plan.write_text(json.dumps({'tasks': [
        {'id': 'worker', 'command': ['sh', '-c', 'echo original > proof && echo worker-ok'], 'worktree': True},
        {'id': 'independent', 'command': ['printf', '%s', '$three words']},
        {'id': 'check', 'reviewOf': 'worker', 'needs': ['independent'],
         'command': ['sh', '-c', 'cat proof "$LIBERTTY_TEAM_DIR/worker.txt"']},
        {'id': 'fails', 'command': ['sh', '-c', 'exit 7']},
        {'id': 'skip', 'needs': ['fails'], 'command': ['touch', 'bad']}
    ]}))
    run('+team', 'check', str(plan))
    tasks = json.loads(run('+team', 'run', str(plan), code=1))
    assert [r['state'] for r in tasks] == ['done', 'done', 'done', 'failed', 'skipped'], tasks
    assert tasks[1]['report'] == '$three words', tasks
    assert tasks[2]['report'].splitlines() == ['original', 'worker-ok'], tasks
    assert tasks[3]['exitCode'] == 7 and not (repo / 'bad').exists() and not (repo / 'proof').exists()
    plan.write_text(json.dumps({'tasks': [
        {'id': 'one', 'command': ['sh', '-c', 'touch one && while [ ! -e two ]; do sleep 0.1; done']},
        {'id': 'two', 'command': ['sh', '-c', 'touch two && while [ ! -e one ]; do sleep 0.1; done']},
        {'id': 'audit', 'command': ['echo', 'checked both'], 'needs': ['one', 'two']}
    ]}))
    success = json.loads(run('+team', 'run', str(plan)))
    assert success[-1]['report'] == 'checked both' and all(row['exitCode'] == 0 for row in success)
    print('Team and Block install passed', flush=True)

    layout = repo / 'workspace.json'
    layout.write_text(json.dumps({'name': 'Desk', 'tabs': [
        {'title': 'Dev', 'root': {'axis': 'h', 'ratio': 0.4, 'children': [
            {'command': ['sleep', '90']}, {'block': 'test-panel'}]}},
        {'root': {'block': 'inbox'}}]}))
    run('+workspace', 'check', str(layout))
    proc = None
    try:
        session = run('+new-session', '--cwd', str(repo), '-e', 'sleep 100').strip()
        proc = subprocess.Popen([binary, '--relaunched-in-background'], env=env, cwd=root)
        deadline = time.monotonic() + 18
        while time.monotonic() < deadline and proc.poll() is None:
            try:
                run('+tab', 'inspect', session, '--json')
                break
            except AssertionError:
                time.sleep(0.3)
        run('+workspace', 'open', str(layout))
        saved = repo / 'saved.json'
        run('+workspace', 'save', str(saved))
        doc = json.loads(saved.read_text())
        assert doc['name'] == 'Desk' and len(doc['tabs']) == 2, doc
        assert doc['tabs'][0]['root']['children'][1]['block'] == 'test-panel', doc
        assert doc['tabs'][0]['root']['children'][0]['command'] == ['sleep', '90'], doc
        assert session not in saved.read_text() and str(repo) not in saved.read_text()
        run('+workspace', 'check', str(saved))
        run('+block', 'open', 'inbox', '--split')
        run('+workspace', 'open', str(saved))
        print('Workspace open, split and export passed', flush=True)
    finally:
        if proc and proc.poll() is None:
            proc.terminate()
            proc.wait(timeout=10)
        run('+daemon', 'stop', '--force')

    script = r'''size:1150x720
wait:0.6
open:libertty-block://test-panel/
wait:1
expect-page:Bridge saved
key:cmd+w
wait:0.4
type:printf '\033]7501;state=blocked:app=codex:kind=question\a'; read answer; echo GOT-$answer
key:enter
wait:1
open:libertty-block://inbox/
wait:1
expect-page:Codex
page-type:textarea=hello
page-click:Send reply
wait:0.6
key:cmd+w
wait:0.4
expect:GOT-hello
action:new_tab
wait:0.6
type:printf '\033]7501;state=blocked:app=codex:kind=permission\a\n1. Yes\n2. No\n'; read -k 1 answer; echo CHOICE-$answer; sleep 10
key:enter
wait:1
open:libertty-block://inbox/
wait:1
expect-page:1. Yes
page-click:2. No
expect-page:Response sent
wait:0.5
key:cmd+w
wait:0.4
expect:CHOICE-2
open:libertty-block://inbox/?view=teams
wait:1
expect-page:3 / 3 done
page-click:audit
expect-page:checked both'''
    try:
        result = run('--ui-probe', script, str(root), '--persist', timeout=45)
        assert 'ui-probe: all passed' in result, result
        print('WebKit API, state, denial, reply, permission choice and review report passed')
    finally:
        if (root / 'd.sock').exists():
            run('+daemon', 'stop', '--force')
        # Give login shells time to finish writing their isolated histories.
        time.sleep(0.5)


if __name__ == '__main__':
    with tempfile.TemporaryDirectory() as directory:
        check(str(Path(sys.argv[1]).resolve()), Path(directory).resolve())
