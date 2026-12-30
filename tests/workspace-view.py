#!/usr/bin/env python3
"""Two real GUI clients, separate Mac homes, one test SSH host. Pass a debug Libertty binary."""
import json
import os
from pathlib import Path
import runpy
import socket
import subprocess
import sys
import tempfile
import time

APP = str(Path(sys.argv[1]).resolve())
SSH = str(Path(__file__).resolve().parent / 'fixtures/fake-ssh')
HOST = 'shared-test-host'
wire = runpy.run_path(str(Path(__file__).parent / 'fixtures/store-layout.py'))
request = wire['request']


def eventually(check, message, seconds=35):
    end = time.monotonic() + seconds
    last = None
    while time.monotonic() < end:
        try:
            last = check()
            if last:
                return last
        except (subprocess.CalledProcessError, FileNotFoundError, ValueError, IndexError, KeyError) as error:
            last = error
        time.sleep(0.2)
    raise AssertionError(f'{message}: {last}')


class Mac:
    def __init__(self, root, name, fontsize):
        self.home = root / name
        cfg = self.home / 'config/libertty'
        cfg.mkdir(parents=True)
        sidebar = 'true' if name == 'mac-a' else 'false'
        (cfg / 'config').write_text(f'auto-update = off\nfont-size = {fontsize}\nwindow-sidebar = {sidebar}\nwindow-save-state = always\n')
        self.env = {k: v for k, v in os.environ.items() if not k.startswith('LIBERTTY_')}
        self.env.update(HOME=str(self.home), CFFIXED_USER_HOME=str(self.home), ZDOTDIR=str(self.home),
                        XDG_CONFIG_HOME=str(cfg.parent), LIBERTTY_CLIENT_ID=name, LIBERTTY_DATA_DIR=str(self.home/'data'),
                        LIBERTTY_DAEMON_SOCKET=str(self.home/'d.sock'), LIBERTTY_DAEMON_LOG=str(self.home/'d.log'),
                        LIBERTTY_SSH=SSH, FAKE_SSH_DOWN=str(self.home/'offline'), FAKE_SSH_HOME=str(root/'remote-home'), FAKE_SSH_SOCKET=str(root/'remote.sock'),
                        FAKE_SSH_LOG=str(root/'remote.log'), FAKE_SSH_TERMINFO=str(root/'remote-home/terminfo'))
        support = subprocess.check_output(['swift','-e','import Foundation; print(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].path)'], env=self.env, text=True)
        assert Path(support.strip()).resolve() == (self.home/'Library/Application Support').resolve()
        self.proc = None

    def cli(self, *args):
        return subprocess.check_output([APP, *args], env=self.env, text=True, stderr=subprocess.PIPE, timeout=20).strip()

    def launch(self):
        self.proc = subprocess.Popen([APP, '--relaunched-in-background'], env=self.env)
        eventually(lambda: self.windows(), 'local window appeared')
        self.cli('+connect', HOST)

    def windows(self):
        return json.loads((self.home/'Library/Application Support/Libertty/windows.json').read_text())['windows']

    def remote(self):
        return next((w for w in self.windows() if w.get('host') == HOST), None)

    def inspect(self, sid):
        return json.loads(self.cli('+tab','inspect','--host',HOST,sid,'--json'))

    def expect(self, sid, focused, zoomed):
        def matches():
            row = self.inspect(sid)
            return row['selected'] and row['focused'] == focused and row['zoomed'] == zoomed
        eventually(matches, f'{self.home.name} expected {focused}, zoom={zoomed}')

    def stop(self):
        if self.proc and self.proc.poll() is None:
            code = 'import AppKit; _ = NSRunningApplication(processIdentifier: Int32(CommandLine.arguments.last!)!)?.terminate()'
            subprocess.run(['swift','-e',code,str(self.proc.pid)], timeout=8)
            try: self.proc.wait(timeout=8)
            except subprocess.TimeoutExpired: self.proc.kill(); self.proc.wait()
        subprocess.run([APP,'+daemon','stop','--force'], env=self.env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def run(root):
    a, b = Mac(root, 'mac-a', 12), Mac(root, 'mac-b', 19)
    try:
        # fake-ssh starts the host with the first Mac's XDG_CONFIG_HOME. A
        # command from B must observe the host's events, not B's local state.
        (a.home / 'config/libertty/init.lua').write_text('''
            local last = ''
            libertty.on('session-started', function(event) last = event.id end)
            libertty.command('last', function() return last end)
        ''')
        a.launch()
        first = eventually(a.remote, 'first host window')['tabs'][0]['panes']['session']
        second = a.cli('+split','--host',HOST, first, '--no-focus')
        third = a.cli('+tab','new','--host',HOST,first,'--no-focus')
        eventually(lambda: len(a.remote()['tabs']) == 2, 'saved both remote tabs')
        # Flush the server copy before the second Mac connects to a host it has never visited.
        a.cli('+layout','--host',HOST,'--json')
        b.launch()
        eventually(b.remote, 'second host window')
        assert b.cli('+script', 'list') == ''
        assert b.cli('+script', 'run', 'last', '--host', HOST) == third
        def relayed():
            action = dict(kind='inspect-tab', host=HOST, id=third, json='1')
            reply = json.loads(request(b.env['LIBERTTY_DAEMON_SOCKET'], 35, json.dumps(action).encode()))
            return reply['result'] == 'ok' and json.loads(reply['text'])['sessions'] == [third]
        eventually(relayed, 'daemon forwarded inspect-tab to the correct Mac')
        flush = request(b.env['LIBERTTY_DAEMON_SOCKET'], 35, json.dumps(dict(kind='save-layout', host=HOST)).encode())
        assert json.loads(flush)['result'] == 'saved', flush
        # An offline close must leave attached mirrors alive.
        assert json.loads(request(str(root/'remote.sock'), 7, json.dumps(dict(id=third, ifUnattached=True)).encode()))['ok']
        for mac in (a, b):
            assert json.loads((mac.home/'data/recent-hosts.json').read_text()) == [HOST]
        assert a.remote()['tabs'][0]['workspaceID'] == b.remote()['tabs'][0]['workspaceID']
        a.cli('+zoom','--host',HOST,second,'--on')
        b.expect(first, second, True)
        b.cli('+zoom','--host',HOST,second,'--off')
        a.expect(first, second, False)
        b.cli('+tab','select','--host',HOST,third)
        a.expect(third, third, False)
        assert a.remote()['fontSize'] != b.remote()['fontSize']
        assert a.remote()['sidebar'] and not b.remote()['sidebar']
        before = [(w['frame'], w['fontSize'], w['sidebar']) for w in (a.remote(), b.remote())]
        a.cli('+tab', 'move', '--host', HOST, third, '--to', '1')
        eventually(lambda: b.inspect(third)['position'] == 1, 'tab order reached peer')
        b.cli('+tab', 'rename', '--host', HOST, third, 'Review')
        eventually(lambda: a.inspect(third)['title'] == 'Review', 'tab title reached peer')
        fourth = b.cli('+split', '--host', HOST, third, '--down', '--ratio', '30', '--no-focus')
        def split_on(mac):
            tree = mac.remote()['tabs'][0]['panes']
            return (tree.get('axis') == 'v' and abs(tree['ratio'] - 0.7) < 0.001 and
                    [leaf['session'] for leaf in tree['children']] == [third, fourth])
        eventually(lambda: split_on(a), 'peer attached new vertical split at 70/30')
        a.cli('+swap-pane', '--host', HOST, third, fourth)
        eventually(lambda: b.inspect(third)['sessions'] == [fourth, third], 'swap reached peer')
        b.cli('+resize-pane', '--host', HOST, fourth, '--equalize')
        eventually(lambda: a.remote()['tabs'][0]['panes']['ratio'] == 0.5, 'equalized split reached peer')
        a.cli('+swap-pane', '--host', HOST, fourth, third)
        eventually(lambda: b.inspect(third)['sessions'] == [third, fourth], 'swapped back')
        fifth = a.cli('+tab', 'new', '--host', HOST, third, '--title', 'Temporary', '--no-focus')
        eventually(lambda: b.inspect(fifth)['position'] == 2, 'peer attached new background tab')
        b.expect(third, third, False)
        b.cli('+tab', 'close', '--host', HOST, fifth)
        eventually(lambda: len(a.remote()['tabs']) == len(b.remote()['tabs']) == 2, 'closed on both Macs')
        eventually(lambda: fifth not in a.cli('+list-sessions', '--host', HOST, '--json'), 'closed session expired')
        # A third attachment outside this workspace must survive both windows
        # closing their tab, including expiration of the original Undo entry.
        mirrored = a.cli('+tab', 'new', '--host', HOST, third, '--no-focus')
        eventually(lambda: b.inspect(mirrored)['position'] == 2, 'both windows show the mirrored session')
        with socket.socket(socket.AF_UNIX) as mirror:
            mirror.settimeout(5)
            mirror.connect(str(root/'remote.sock'))
            wire['send'](mirror, 3, json.dumps(dict(id=mirrored)).encode())
            assert wire['receive'](mirror)[0] == 102
            def attachments():
                rows = json.loads(a.cli('+list-sessions', '--host', HOST, '--json'))
                return next((row['clients'] for row in rows if row['id'] == mirrored), None)
            eventually(lambda: attachments() == 3, 'all three mirrors attached')
            a.cli('+tab', 'close', '--host', HOST, mirrored)
            eventually(lambda: attachments() == 1, 'independent mirror survived close and Undo expiry')
            wire['send'](mirror, 7, b'{}')
            eventually(lambda: attachments() is None, 'last mirror ended its session')
        # Replace the host daemon under both clients. Neither opens a fresh session.
        host_env = dict(a.env, LIBERTTY_DAEMON_SOCKET=str(root/'remote.sock'))
        down = b.home/'offline'
        down.touch()
        subprocess.run([APP,'+daemon','restart'], env=host_env, check=True, stdout=subprocess.DEVNULL)

        def viewers():
            data = json.loads(subprocess.check_output([APP,'+clients','--json'], env=host_env, text=True))
            clients = data if isinstance(data, list) else data['clients']
            return sum(c.get('client') == 'workspace view' for c in clients)

        eventually(lambda: viewers() == 1, 'first client reconnected while second was offline')
        a.cli('+tab', 'move', '--host', HOST, third, '--to', '2')
        a.cli('+zoom','--host',HOST,first,'--on')
        key = a.remote()['tabs'][0]['workspaceID']
        def saved():
            checkpoint = json.loads((root/'remote.sock.layouts').read_text())
            view = checkpoint['views'][key]['view']
            return view['session'] == first and view['zoomed'] and view['tabs'][0]['panes']['axis'] == 'h'
        eventually(saved, 'host accepted focus while the other client was offline')
        down.unlink()
        eventually(lambda: viewers() == 2, 'both workspace subscriptions reconnected')
        b.expect(first, first, True)
        eventually(lambda: b.inspect(third)['position'] == 2, 'offline peer caught up with tab move')
        assert b.inspect(fourth)['sessions'] == [third, fourth]
        after = [(w['frame'], w['fontSize'], w['sidebar']) for w in (a.remote(), b.remote())]
        assert before == after, (before, after)
        print('workspace-view: all passed')
    finally:
        try: b.stop()
        finally:
            a.stop()
            subprocess.run([APP,'+daemon','stop','--force'],env=dict(a.env, LIBERTTY_DAEMON_SOCKET=str(root/'remote.sock')), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            # Give macOS time to flush per-user settings after the GUI exits.
            time.sleep(0.5)


if __name__ == '__main__':
    with tempfile.TemporaryDirectory(prefix='lv-', dir='/tmp') as folder:
        run(Path(folder))
