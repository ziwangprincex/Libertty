#!/usr/bin/env python3
"""Real Mac window, private home and daemon. Run: python3 tests/layout-reopen.py .build/debug/Libertty"""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time


def check(app, root):
    env = {k: v for k, v in os.environ.items() if not k.startswith('LIBERTTY_')}
    env.update(HOME=str(root), CFFIXED_USER_HOME=str(root), XDG_CONFIG_HOME=str(root / 'config'),
               ZDOTDIR=str(root), LIBERTTY_CLIENT_ID='layout-reopen', LIBERTTY_DATA_DIR=str(root / 'data'),
               LIBERTTY_DAEMON_SOCKET=str(root / 'd.sock'), LIBERTTY_DAEMON_LOG=str(root / 'd.log'))
    support = subprocess.check_output(['swift', '-e', 'import Foundation; print(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].path)'], env=env, text=True, timeout=10).strip()
    assert Path(support).resolve() == (root / 'Library/Application Support').resolve(), support
    config = root / 'config/libertty/config'
    config.parent.mkdir(parents=True)
    config.write_text('auto-update = off\nwindow-save-state = always\n')

    def cli(*args):
        return subprocess.check_output([app, *args], env=env, text=True, timeout=15, stderr=subprocess.PIPE)

    def quit_app(proc):
        code = ('import AppKit; let pid = Int32(CommandLine.arguments.last!)!; '
                'exit(NSRunningApplication(processIdentifier: pid)?.terminate() == true ? 0 : 1)')
        subprocess.run(['swift', '-e', code, str(proc.pid)], check=True, timeout=10)
        proc.wait(timeout=15)

    def wait_for_tab(proc, title=None):
        deadline = time.monotonic() + 20
        while proc.poll() is None and time.monotonic() < deadline:
            try:
                row = json.loads(cli('+tab', 'inspect', session, '--json'))
                if session in row['sessions'] and (title is None or row['title'] == title):
                    return
            except subprocess.CalledProcessError:
                pass  # The new app may not have restored the tab or registered its listener yet.
            time.sleep(0.2)
        raise RuntimeError('the running window did not restore the expected tab')

    proc = None
    try:
        session = cli('+new-session', '--cwd', str(root), '-e', '/bin/sleep', '180').strip()
        proc = subprocess.Popen([app, '--relaunched-in-background'], env=env)
        wait_for_tab(proc)
        cli('+tab', 'rename', session, 'BeforeQuit')
        wait_for_tab(proc, 'BeforeQuit')
        pid = json.loads(cli('+list-sessions', '--json'))[0]['pid']
        quit_app(proc)
        remaining = json.loads(cli('+list-sessions', '--json'))
        assert [(s['id'], s['pid'], s['clients']) for s in remaining] == [(session, pid, 0)], remaining
        assert (root / 'Library/Application Support/Libertty/windows.json').is_file()
        cli('+tab', 'rename', session, 'ChangedWhileQuit')
        proc = subprocess.Popen([app, '--relaunched-in-background'], env=env)
        wait_for_tab(proc, 'ChangedWhileQuit')
    finally:
        try:
            if proc and proc.poll() is None:
                try:
                    quit_app(proc)
                finally:
                    if proc.poll() is None:
                        proc.kill()
                        proc.wait()
        finally:
            subprocess.run([app, '+daemon', 'stop', '--force'], env=env, timeout=10, stdout=subprocess.DEVNULL)


if __name__ == '__main__':
    with tempfile.TemporaryDirectory(prefix='libertty-reopen-', dir='/tmp') as directory:
        check(str(Path(sys.argv[1]).resolve()), Path(directory))
    print('layout-reopen: all passed')
