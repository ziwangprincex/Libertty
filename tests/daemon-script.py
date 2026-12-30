"""Resident Lua runs on a private daemon even with no GUI or event subscriber."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile


def check(root):
    env = {k: v for k, v in os.environ.items() if not k.startswith('LIBERTTY_')}
    env.update(LIBERTTY_DAEMON_SOCKET=str(root / 'd.sock'), LIBERTTY_DAEMON_LOG=str(root / 'd.log'),
               LIBERTTY_DATA_DIR=str(root), ZDOTDIR=str(root), XDG_CONFIG_HOME=str(root / 'config'))
    config = root / 'config/libertty'
    config.mkdir(parents=True)
    init = config / 'init.lua'

    def cli(*args, status=0):
        result = subprocess.run([sys.argv[1], *args], env=env, capture_output=True, text=True, timeout=15)
        assert result.returncode == status, (args, result.returncode, result.stdout, result.stderr)
        return (result.stderr if status else result.stdout).strip()

    init.write_text('''
        assert(not io and not os and not debug and not load and not require)
        local last = ''
        libertty.on('session-started', function(e)
          assert(e.event == 'session-started' and e.time > 0 and e.json:find(e.id, 1, true))
          last = e.id
        end)
        libertty.command('last', function(prefix) return prefix .. last end)
        libertty.command('loop', function() while true do end end)
        libertty.command('allocate', function() return string.rep('x', 9000000) end)
    ''')
    try:
        session = cli('+new-session', '--cwd', '/tmp', '-e', 'sh')
        assert cli('+script', 'list').splitlines() == ['allocate', 'last', 'loop']
        assert cli('+script', 'run', 'last', '最近 ') == '最近 ' + session
        assert 'instruction limit' in cli('+script', 'run', 'loop', status=1)
        assert 'memory' in cli('+script', 'run', 'allocate', status=1)
        assert 'unknown script command' in cli('+script', 'run', 'missing', status=1)
        for broken in ['invalid = ', 'while true do end']:
            init.write_text(broken)
            assert 'init.lua' in cli('+script', 'reload', status=1)
            assert json.loads(cli('+api', 'call', 'scriptRun', '{"name":"last"}'))['text'] == session
        init.write_text('libertty.command("answer", function() return 42 end)')
        assert cli('+script', 'reload') == 'answer'
        assert cli('+script', 'run', 'answer') == '42'
        assert session in cli('+list-sessions', '--json')
        (config / 'config').write_text('remote-control = false\n')
        assert cli('+script', 'list') == 'answer'
        assert 'remote-control' in cli('+script', 'run', 'answer', status=1)
        assert 'remote-control' in cli('+script', 'reload', status=1)
        (config / 'config').unlink()
        init.unlink()
        assert cli('+script', 'reload') == ''
        assert cli('+script', 'list') == ''
    finally:
        (config / 'config').unlink(missing_ok=True)
        cli('+daemon', 'stop', '--force')


with tempfile.TemporaryDirectory(prefix='lua-', dir='/tmp') as folder:
    check(Path(folder))
print('daemon-script: all passed')
