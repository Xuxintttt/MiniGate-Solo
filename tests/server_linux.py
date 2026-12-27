"""Run explicitly as root on an isolated Linux test machine with systemd.
Tests run in freshly unshared network namespaces with no upstream interface.
No host routes or host firewall rules are touched. Test-only service names,
runtime units, namespaced processes, and a short timer are removed on exit.
"""
import contextlib
import ctypes
import json
import os
from pathlib import Path
import secrets
import shutil
import subprocess as sp
import sys
import tempfile
import time
import socket

SOURCE = Path(__file__).resolve().parents[1] / 'gateway/server/policy.py'
HOST = '9.9.9.9'
EXIT = '8.8.4.4'
PEER = '192.168.49.21'
CONN = PEER + ' 45678 ' + HOST + ' 22'


def isolate():
    old = os.stat('/proc/self/ns/net').st_ino
    if ctypes.CDLL(None).unshare(0x40000000) != 0:
        raise SystemExit('CLONE_NEWNET unavailable')
    if os.stat('/proc/self/ns/net').st_ino == old or socket.if_nameindex() != [(1, 'lo')]:
        raise SystemExit('Could not verify isolated network')
    cmd('ip', 'link', 'set', 'lo', 'up')


def cmd(*args, check=True, **kw):
    p = sp.run(args, capture_output=True, timeout=50, text=True, **kw)
    if check and p.returncode:
        raise RuntimeError((args, p.stdout[:600], p.stderr[:300]))
    return p.stdout.strip()


def network(peer=None):
    if peer is None:
        cmd('ip', 'link', 'add', 'ens18', 'type', 'dummy')
    else:
        cmd('ip', 'link', 'add', 'ens18', 'type', 'veth', 'peer', 'name', 'mac-lab')
        cmd('ip', 'link', 'set', 'mac-lab', 'netns', str(peer))
    cmd('ip', 'link', 'set', 'ens18', 'up')
    cmd('ip', 'addr', 'add', HOST + '/24', 'dev', 'ens18')
    cmd('ip', 'addr', 'add', EXIT + '/32', 'dev', 'ens18')
    cmd('ip', 'route', 'add', 'default', 'via', '9.9.9.1', 'dev', 'ens18', 'proto', 'static', 'metric', '42')


class Isolated:
    def __init__(self, delay):
        self.root = Path(tempfile.mkdtemp(prefix='mg-qa-', dir='/run'))
        self.session = self.root.name
        self.units = [self.session + suffix for suffix in ('-guard.service', '-route.service')]
        self.manager = self.root / 'policy.py'
        self.base = self.root / 'private'
        self.ns = '/proc/%d/ns/net' % os.getpid()
        self.timers = []
        code = SOURCE.read_text()
        def sub(old, new):
            nonlocal code
            if old not in code:
                raise RuntimeError('fixture drift: ' + old)
            code = code.replace(old, new)
        sub("BASE = Path('/etc/minigate-solo')", 'BASE = Path(' + repr(str(self.base)) + ')')
        sub("UNITS = Path('/etc/systemd/system')", "UNITS = Path('/run/systemd/system')")
        sub("RUNTIME = Path('/run')", 'RUNTIME = Path(' + repr(str(self.root)) + ')')
        sub("FIRE = 'cage-residential.service'", 'FIRE = ' + repr(self.units[0]))
        sub("ROUTE = 'minigate-solo-route.service'", 'ROUTE = ' + repr(self.units[1]))
        sub('TIMEOUT = 180', 'TIMEOUT = ' + str(delay))
        sub("return 'minigate-fallback-' + d['tx']", "return '" + self.session + "-' + d['tx']")
        sub("run('systemd-run', '--quiet',", "run('systemd-run', '--quiet', '--property=NetworkNamespacePath=" + self.ns + "',")
        sub("[Service]\\nType=oneshot", "[Service]\\nNetworkNamespacePath=" + self.ns + "\\nType=oneshot")
        sub("Wants=network-online.target\\nAfter=network-online.target ", "After=")
        sub('Wants=network-pre.target\\n', '')
        sub("run('systemctl', 'enable',", "run('systemctl','--runtime','enable',")
        sub("run('systemctl', 'disable',", "run('systemctl','--runtime','disable',")
        sub("== 'enabled'", "in ('enabled','enabled-runtime')")
        sub("    os.umask(0o077)", """    assert os.stat('/proc/self/ns/net').st_ino==%d
    os.umask(0o077)""" % os.stat('/proc/self/ns/net').st_ino)
        self.manager.write_text(code)
        self.manager.chmod(0o600)

    def invoke(self, *args, failure=None):
        p = sp.run(['/usr/bin/python3', '-I', str(self.manager), *args], text=True, capture_output=True, timeout=55)
        try:
            obj = json.loads(p.stdout)
        except ValueError as exc:
            raise RuntimeError(p.stderr[:500]) from exc
        if failure:
            assert p.returncode and obj.get('error') == failure, obj
        elif p.returncode:
            print(cmd('journalctl', '-b', '-n', '18', '-u', self.units[0], '-u', self.units[1],
                      '--no-pager', check=False), flush=True)
            raise RuntimeError(obj)
        return obj

    def stage(self):
        plan = self.invoke('inspect', HOST, EXIT, CONN)
        assert plan['status'] == 'plan' and not plan['package'] and plan['nic'] == 'ens18'
        tx = secrets.token_hex(16)
        self.timers.append(self.session + '-' + tx)
        result = self.invoke('stage', HOST, EXIT, CONN, tx, plan['hash'])
        assert result == {'status': 'staged', 'tx': tx}
        return tx

    def cleanup(self):
        for x in self.timers:
            cmd('systemctl', 'stop', x + '.timer', x + '.service', check=False)
        for name in self.units:
            cmd('systemctl', 'stop', name, check=False)
            cmd('systemctl', '--runtime', 'disable', name, check=False)
            path = Path('/run/systemd/system') / name
            if path.is_file() and str(self.base) in path.read_text():
                path.unlink()
        cmd('systemctl', 'daemon-reload', check=False)
        if self.root.parent == Path('/run') and self.session.startswith('mg-qa-') and not self.root.is_symlink():
            shutil.rmtree(self.root)


def firewall_tests(seconds=13):
    isolate()
    network()
    lab = Isolated(seconds)
    try:
        baseline = cmd('ip', '-j', '-4', 'route', 'show', 'default')
        plan = lab.invoke('inspect', HOST, EXIT, CONN)
        assert plan['status'] == 'plan' and not lab.base.exists()
        lab.invoke('inspect', EXIT, HOST, CONN, failure='ssh-endpoint')
        lab.invoke('inspect', HOST, '8.8.8.8', CONN, failure='interface')
        lab.invoke('stage', HOST, EXIT, CONN, secrets.token_hex(16), '0'*64, failure='changed')
        cmd('ip', 'rule', 'add', 'pref', '42', 'from', HOST, 'table', '42')
        lab.invoke('inspect', HOST, EXIT, CONN, failure='policy')
        cmd('ip', 'rule', 'del', 'pref', '42')
        cmd('nft', 'add', 'table', 'inet', 'unrelated')
        lab.invoke('inspect', HOST, EXIT, CONN, failure='firewall-conflict')
        assert cmd('nft', 'list', 'tables') == 'table inet unrelated'
        cmd('nft', 'delete', 'table', 'inet', 'unrelated')
        with socket.socket() as busy:
            busy.bind((HOST,8080))
            busy.listen()
            lab.invoke('inspect', HOST, EXIT, CONN, failure='in-use')
        assert cmd('ip', '-j', '-4', 'route', 'show', 'default') == baseline
        print('PASS read-only, swapped/unbound IP, topology drift, policy route, conflicting table', flush=True)
        tx = lab.stage()
        assert lab.invoke('verify', tx)['status'] == 'staged'
        lab.invoke('confirm', 'a'*32, failure='tx')
        assert 'src '+EXIT in cmd('ip', 'route', 'get', '1.1.1.1')
        assert 'src '+EXIT in cmd('ip', 'route', 'get', '223.5.5.5')
        assert cmd('nft', '-nn', 'list', 'table', 'inet', 'cage_residential').count('policy drop;') == 2
        assert lab.invoke('confirm', tx)['status'] == 'confirmed'
        assert lab.invoke('confirm', tx)['status'] == 'confirmed'
        assert lab.invoke('expire', tx)['status'] == 'confirmed'
        assert lab.invoke('inspect', HOST, EXIT, CONN)['status'] == 'existing'
        # Loss of transient kernel state, then a real service restart.
        cmd('systemctl', 'stop', lab.units[1], lab.units[0])
        cmd('nft', 'delete', 'table', 'inet', 'cage_residential')
        cmd('ip', 'route', 'change', 'default', 'via', '9.9.9.1', 'dev', 'ens18', 'proto', 'static', 'metric', '42')
        cmd('systemctl', 'start', lab.units[0], lab.units[1])
        assert lab.invoke('verify', tx)['status'] == 'confirmed'
        assert lab.invoke('restore')['status'] == 'restored'
        assert cmd('ip', '-j', '-4', 'route', 'show', 'default') == baseline
        assert not cmd('nft', 'list', 'tables')
        print('PASS systemd units, both source lookups, two nft hooks, commit, recheck, reload, explicit restore', flush=True)
        tx = lab.stage()
        print('Provisional change applied, leaving timer to run independently',seconds,flush=True)
        started=time.monotonic()
        for _ in range(4*(seconds+22)):
            if not lab.base.exists():
                break
            time.sleep(.25)
        assert not lab.base.exists()
        assert cmd('ip', '-j', '-4', 'route', 'show', 'default') == baseline
        assert not cmd('nft', 'list', 'tables')
        elapsed=time.monotonic()-started
        print('PASS autonomous expiry and exact previous default restored',round(elapsed,2),'seconds after setup',flush=True)
        assert elapsed>=seconds-12
        # Simulate the volatile losses of a reboot before acceptance. No reboot
        # of this test host occurs. Both persistent units must remain inactive.
        tx=lab.stage()
        cmd('systemctl','stop',lab.timers[-1]+'.timer',lab.units[1],lab.units[0])
        cmd('nft','delete','table','inet','cage_residential')
        cmd('ip','route','change','default','via','9.9.9.1','dev','ens18','proto','static','metric','42')
        (lab.root/('minigate-solo-'+tx+'.pending')).unlink()
        cmd('systemctl','start',lab.units[0],lab.units[1],check=False)
        assert all(cmd('systemctl','is-active',unit,check=False)=='inactive' for unit in lab.units)
        assert not cmd('nft','list','tables')
        assert cmd('ip','-j','-4','route','show','default')==baseline
        plan=lab.invoke('inspect',HOST,EXIT,CONN)
        assert plan['stale'] and lab.base.exists()
        next_tx=lab.stage()
        assert next_tx!=tx
        lab.invoke('confirm',tx,failure='tx')
        assert lab.invoke('expire',next_tx)['status']=='restored'
        print('PASS pending boot conditions inert, preview, fresh authorization and stale ID rejection',flush=True)
    finally:
        lab.cleanup()


if __name__ == '__main__':
    if sys.argv[1:] not in (['--isolated'],['--isolated','--full-timeout']) or os.getuid() != 0:
        raise SystemExit('Use an isolated systemd test machine and --isolated')
    firewall_tests(180 if '--full-timeout' in sys.argv else 13)
