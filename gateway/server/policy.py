#!/usr/bin/python3 -I
"""MiniGate Solo: dedicated two-address Linux host, no daemon or listening port.

The Mac sends this fixed program over an authenticated SSH session. Only an
approved plan can call 'stage'. Installation is provisional until the matching
gateway has verified every admission condition and called 'confirm'. No SSH
password, client address, cloud token or Mac identity is written on the server.
"""
import contextlib
import fcntl
import hashlib
import ipaddress
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import time

BASE = Path('/etc/minigate-solo')
UNITS = Path('/etc/systemd/system')
RUNTIME = Path('/run')
FIRE = 'cage-residential.service'
ROUTE = 'minigate-solo-route.service'
TABLE = 'cage_residential'
PYTHON = '/usr/bin/python3'
TIMEOUT = 180
PATH = '/usr/sbin:/usr/bin:/sbin:/bin'
ENV = {'PATH': PATH, 'LC_ALL': 'C', 'HOME': '/root', 'SYSTEMD_PAGER': 'cat',
       'DEBIAN_FRONTEND': 'noninteractive'}
SAFE_DEVICE = re.compile(r'[a-zA-Z][a-zA-Z0-9_.-]{0,14}')
TOKEN = re.compile(r'[a-f0-9]{32}')
TARGETS = ('1.1.1.1', '223.5.5.5')


class Blocked(Exception):
    pass


def check(condition, code):
    if not condition:
        raise Blocked(code)


def run(*args, data=None, timeout=10, optional=False, reason='command'):
    try:
        p = subprocess.run(args, input=data, stdin=subprocess.DEVNULL if data is None else None,
                           capture_output=True, text=True, timeout=timeout, env=ENV, cwd='/')
    except (OSError, subprocess.SubprocessError, UnicodeError):
        raise Blocked(reason) from None
    check(len(p.stdout) <= 262144, reason)
    if optional and p.returncode:
        return None
    check(p.returncode == 0, reason)
    return p.stdout.strip()


def canonical(obj):
    return json.dumps(obj, separators=(',', ':'), sort_keys=True).encode('ascii')


def digest(data):
    return hashlib.sha256(data).hexdigest()


def as_ip(addr):
    ip = ipaddress.IPv4Address(addr)
    check(str(ip) == addr and ip.is_global and not ip.is_multicast and
          not ip.is_reserved and not ip.is_loopback and not ip.is_link_local, 'address')
    return ip


def present(path):
    return os.path.lexists(path)


def trusted(path, directory=False):
    s = path.lstat()
    check(s.st_uid == 0 and not (s.st_mode & 0o022) and
          (stat.S_ISDIR(s.st_mode) if directory else stat.S_ISREG(s.st_mode) and s.st_nlink == 1),
          'owner')


def put(path, payload):
    # Only create brand-new files, with atomic publication and no symlink traversal.
    trusted(path.parent, True)
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix='.mg-')
    try:
        with os.fdopen(fd, 'wb') as handle:
            handle.write(payload)
            os.fchmod(handle.fileno(), 0o644 if path.parent == UNITS else 0o600)
            handle.flush()
            os.fsync(handle.fileno())
        os.link(tmp, path)
    finally:
        os.unlink(tmp)
    d = os.open(path.parent, os.O_DIRECTORY)
    try:
        os.fsync(d)
    finally:
        os.close(d)


def table_rules(host, exit_ip):
    as_ip(host)
    as_ip(exit_ip)
    common = ['oifname "lo" accept',
              'ip saddr ' + exit_ip + ' accept',
              'ip saddr ' + host + ' ct direction reply tcp sport 22 ct state established accept',
              'ip6 daddr { fe80::/10, ff02::/16 } icmpv6 type { 133, 135, 136 } accept']
    return ['table inet ' + TABLE + ' {', 'chain cage_output {',
            'type filter hook output priority 0; policy drop;', *common,
            'reject with icmpx type admin-prohibited', '}', 'chain cage_post {',
            'type filter hook postrouting priority 110; policy drop;', *common,
            'drop', '}', '}']


def nft_input(d):
    return 'create table inet ' + TABLE + '\n' + '\n'.join(table_rules(d['host'], d['exit'])) + '\n'


def live_table():
    tables = run('nft', 'list', 'tables', reason='nft').splitlines()
    if 'table inet ' + TABLE not in tables:
        return None
    return run('nft', '-nn', 'list', 'table', 'inet', TABLE, reason='nft')


def matches_table(d, text):
    expected = table_rules(d['host'], d['exit'])
    def normal(row):
        row = ' '.join(row.split())
        row = re.sub(r'counter packets [0-9]+ bytes [0-9]+ ', '', row)
        return (row.replace('ct direction 1 ', 'ct direction reply ')
                .replace('ct state 0x2 ', 'ct state established ')
                .replace('reject with icmpx 3', 'reject with icmpx type admin-prohibited')
                .replace('reject with icmpx type 3', 'reject with icmpx type admin-prohibited'))
    return bool(text) and [normal(row) for row in text.splitlines() if row.strip()] == expected


def default_route():
    rows = json.loads(run('ip', '-j', '-4', 'route', 'show', 'table', 'main', 'default', reason='route'))
    check(len(rows) == 1, 'route')
    r = rows[0]
    check(set(r) <= {'dst', 'gateway', 'dev', 'protocol', 'metric', 'prefsrc', 'flags', 'scope'} and
          r.get('dst') == 'default' and r.get('scope', 'global') == 'global' and
          r.get('protocol', 'boot') in ('boot', 'static') and
          r.get('flags', []) in ([], ['onlink']) and
          type(r.get('metric', 0)) is int and 0 <= r.get('metric', 0) < 2**32 and
          SAFE_DEVICE.fullmatch(r.get('dev', '')) and r.get('gateway'), 'route')
    gateway = ipaddress.IPv4Address(r['gateway'])
    check(not (gateway.is_multicast or gateway.is_unspecified or gateway.is_loopback), 'route')
    if 'prefsrc' in r:
        ipaddress.IPv4Address(r['prefsrc'])
    return r


def check_rules():
    rows = json.loads(run('ip', '-j', '-4', 'rule', 'list', reason='policy'))
    check(len(rows) == 3, 'policy')
    for row, (prio, table) in zip(rows, ((0, 'local'), (32766, 'main'), (32767, 'default'))):
        check(set(row) <= {'priority', 'src', 'table', 'protocol'} and
              row.get('priority') == prio and row.get('table') == table and row.get('src') == 'all', 'policy')


def interfaces(d):
    dev = d['route']['dev']
    rows = json.loads(run('ip', '-j', '-4', 'addr', 'show', reason='interface'))
    found = {}
    extra = False
    for row in rows:
        for addr in row.get('addr_info', []):
            if addr.get('scope') != 'global':
                continue
            ip = addr.get('local')
            if ip in (d['host'], d['exit']):
                check(row.get('ifname') == dev and 'UP' in row['flags'] and ip not in found,
                      'interface')
                check(not any(addr.get(k) for k in ('dynamic', 'tentative', 'deprecated', 'dadfailed')) and
                      addr.get('valid_life_time') in (4294967295, 'forever') and
                      addr.get('preferred_life_time') in (4294967295, 'forever'), 'dynamic')
                found[ip] = addr['prefixlen']
            elif ipaddress.IPv4Address(ip).is_global:
                extra = True
    check(set(found) == {d['host'], d['exit']}, 'interface')
    check(not extra, 'extras')
    check(d['route']['gateway'] not in found, 'route')
    return found


def preferred(d):
    return dict(d['route'], prefsrc=d['exit'])


def change_route(r):
    args = ['ip', '-4', 'route', 'change', 'default', 'via', r['gateway'], 'dev', r['dev'],
            'proto', r.get('protocol', 'boot')]
    if 'metric' in r:
        args += ['metric', str(r['metric'])]
    if 'prefsrc' in r:
        args += ['src', r['prefsrc']]
    run(*args, *r.get('flags', []), reason='route-write')


def selected(d):
    for target in TARGETS:
        route = json.loads(run('ip', '-j', '-4', 'route', 'get', target, reason='route-read'))
        check(len(route) == 1 and route[0].get('dev') == d['route']['dev'] and
              route[0].get('prefsrc') == d['exit'] and
              route[0].get('gateway') == d['route']['gateway'], 'route-read')


def active(name):
    return run('systemctl', 'is-active', name, optional=True) == 'active'


def enabled(name):
    return run('systemctl', 'is-enabled', name, optional=True) == 'enabled'


def available(stale=False):
    if not stale:
        check(not present(BASE), 'occupied')
        for name in (FIRE, ROUTE):
            check(not present(UNITS / name) and not present(UNITS / (name + '.d')) and
                  run('systemctl', 'show', '-p', 'LoadState', '--value', name) == 'not-found' and
                  not run('systemctl', 'show', '-p', 'DropInPaths', '--value', name), 'occupied')
    # The return path of other public TCP services would be interrupted.
    # Query only local listening endpoints, never processes or remote hosts.
    if shutil.which('ss', path=PATH):
        for line in run('ss', '-H', '-ltn', reason='in-use').splitlines():
            cols = line.split()
            check(len(cols) >= 4, 'in-use')
            addr, port = cols[3].rsplit(':', 1)
            if port == '22':
                continue
            addr = addr.strip('[]').split('%')[0]
            check(addr != '*' and ipaddress.ip_address(addr).is_loopback, 'in-use')
    # Ubuntu frequently starts the ufw oneshot with the firewall disabled.
    # Require both a disabled setting and a clean live ruleset in that case.
    if active('ufw.service') or enabled('ufw.service'):
        cfg = Path('/etc/ufw/ufw.conf')
        check(cfg.is_file() and re.findall(r'(?m)^\s*ENABLED\s*=\s*(\S+)', cfg.read_text()) == ['no'],
              'firewall-conflict')
    for name in ('firewalld.service', 'docker.service', 'netfilter-persistent.service'):
        check(not active(name) and not enabled(name), 'firewall-conflict')
    for tool in ('iptables-save', 'ip6tables-save', 'iptables-legacy-save', 'ip6tables-legacy-save'):
        if shutil.which(tool, path=PATH):
            listing = run(tool, reason='firewall-conflict')
            check(not re.search(r'(?m)^(-A |:[^ ]+ (?:DROP|REJECT))', listing), 'firewall-conflict')
    if shutil.which('nft', path=PATH):
        check(not run('nft', 'list', 'tables', reason='nft'), 'firewall-conflict')


def inspect(host, exit_ip, connection):
    as_ip(host)
    as_ip(exit_ip)
    check(host != exit_ip and connection.split()[2:] == [host, '22'], 'ssh-endpoint')
    check(os.geteuid() == 0 and sys.version_info >= (3, 8), 'privilege')
    check(Path('/run/systemd/system').is_dir() and
          all(shutil.which(cmd, path=PATH) for cmd in ('ip', 'systemctl', 'systemd-run')), 'dependencies')
    if active(FIRE) and enabled(FIRE) and shutil.which('nft', path=PATH):
        if present(BASE):
            d = state()
            check(d['host'] == host and d['exit'] == exit_ip and committed(d), 'occupied')
            verify_server(d)
        else:
            check(matches_table({'host': host, 'exit': exit_ip}, live_table()), 'existing')
        return {'status': 'existing'}
    check_rules()
    route = default_route()
    d = {'host': host, 'exit': exit_ip, 'route': route, 'boot': Path('/proc/sys/kernel/random/boot_id').read_text().strip()}
    d['prefixes'] = interfaces(d)
    check(route.get('prefsrc') in (None, host, exit_ip), 'route')
    # Distinct gateways and custom routes must not be silently replaced.
    for target in TARGETS:
        item = json.loads(run('ip', '-j', '-4', 'route', 'get', target))[0]
        check(item.get('dev') == route['dev'] and item.get('gateway') == route['gateway'], 'route')
    if present(BASE):
        old = state()
        # A reboot discards the timer and uncommitted kernel state. Disabled
        # conditions keep both provisional units inert. Reclaim only our exact,
        # inactive artifacts after a new preview and fresh explicit approval.
        check(not committed(old) and not present(pending_file(old)) and
              old['host'] == host and old['exit'] == exit_ip and old['route'] == route and
              not active(FIRE) and not active(ROUTE) and not active(timer(old) + '.timer') and
              live_table() is None, 'occupied')
        owned(old)
        d['stale'] = old['tx']
    available(bool(d.get('stale')))
    d['package'] = not bool(shutil.which('nft', path=PATH))
    if d['package']:
        check(shutil.which('apt-get', path=PATH) and
              re.search(r'(?m)^ID="?(ubuntu|debian)"?$', Path('/etc/os-release').read_text()), 'nft-missing')
    else:
        run('nft', '--check', '-f', '-', data=nft_input(d), reason='nft')
    return d


def install_nft():
    # Package changes require separate disclosure in the plan. Never upgrade
    # existing packages or remove other services as part of network setup.
    common = ['apt-get', '-o', 'Acquire::Retries=0', '-o', 'Acquire::http::Timeout=8',
              '-o', 'Acquire::https::Timeout=8', '-o', 'APT::Get::AllowUnauthenticated=false',
              '-o', 'Acquire::AllowInsecureRepositories=false']
    run(*common, 'update', timeout=60, reason='package')
    args = ['-y', '--no-install-recommends', '--no-upgrade', '--no-remove', 'install', 'nftables']
    plan = run(*common, '-s', *args, timeout=25, reason='package')
    allowed = re.compile(r'(?:nftables|libnftables[0-9]+|libnftnl[0-9]+|libmnl[0-9]+|libxtables[0-9]+|libjansson[0-9]+|libedit[0-9]+|libbsd[0-9]+|libmd[0-9]+|libreadline[0-9]+(?:t64)?)')
    new = [line.split()[1] for line in plan.splitlines() if line.startswith(('Inst ', 'Conf '))]
    check('nftables' in new and all(allowed.fullmatch(name) for name in new) and
          re.search(r'(?m)^0 upgraded,',plan) and not re.search(r'(?m)^(Remv |Inst \S+ \[)', plan), 'package')
    run(*common, *args, timeout=100, reason='package')
    check(shutil.which('nft', path=PATH), 'package')


def pending_file(d):
    return RUNTIME / ('minigate-solo-' + d['tx'] + '.pending')


def timer(d):
    return 'minigate-fallback-' + d['tx']


def units(d):
    shared = ('ConditionPathExists=|' + str(BASE / 'committed') + '\n'
              'ConditionPathExists=|' + str(pending_file(d)) + '\n')
    service = ('[Service]\nType=oneshot\nRemainAfterExit=yes\nTimeoutStartSec=75s\n'
               'ExecStart=' + PYTHON + ' -I ' + str(BASE / 'policy.py') + ' ')
    fire = ('[Unit]\nDescription=MiniGate Solo egress guard\n'
            'DefaultDependencies=no\nAfter=local-fs.target nftables.service\n'
            'Before=network-pre.target shutdown.target\nWants=network-pre.target\n'
            'Conflicts=shutdown.target\n' + shared + service + 'firewall\n'
            '[Install]\nWantedBy=sysinit.target\n')
    route = ('[Unit]\nDescription=MiniGate Solo preferred IPv4 source\n'
             'Wants=network-online.target\nAfter=network-online.target ' + FIRE + '\n'
             'Requires=' + FIRE + '\n' + shared + service + 'route\n'
             '[Install]\nWantedBy=multi-user.target\n')
    return {FIRE: fire.encode(), ROUTE: route.encode()}


def state():
    check(present(BASE), 'missing')
    trusted(BASE, True)
    for name in ('policy.py', 'before.json'):
        trusted(BASE / name)
    d = json.loads((BASE / 'before.json').read_bytes())
    check(TOKEN.fullmatch(d['tx']) and digest((BASE / 'policy.py').read_bytes()) == d['program'], 'owner')
    check(d['route']['dev'] and SAFE_DEVICE.fullmatch(d['route']['dev']), 'owner')
    as_ip(d['host'])
    as_ip(d['exit'])
    return d


def owned(d):
    for name, data in units(d).items():
        trusted(UNITS / name)
        check((UNITS / name).read_bytes() == data and
              run('systemctl', 'show', '-p', 'FragmentPath', '--value', name) == str(UNITS / name) and
              not run('systemctl', 'show', '-p', 'DropInPaths', '--value', name), 'services')


def committed(d):
    p = BASE / 'committed'
    if not present(p):
        return False
    trusted(p)
    check(p.read_text().strip() == d['tx'], 'owner')
    return True


def verify_server(d):
    owned(d)
    for name in (FIRE, ROUTE):
        check(active(name) and enabled(name), 'services')
    check_rules()
    check(interfaces(d) == d['prefixes'], 'interface')
    check(matches_table(d, live_table()), 'nft-read')
    check(default_route() == preferred(d), 'route-read')
    selected(d)


def service(action):
    d = state()
    check(committed(d) or pending_file(d).is_file(), 'unconfirmed')
    if action == 'firewall':
        current = live_table()
        if current is None:
            run('nft', '--check', '-f', '-', data=nft_input(d), reason='nft')
            run('nft', '-f', '-', data=nft_input(d), reason='nft-write')
        check(matches_table(d, live_table()), 'nft-read')
    else:
        check(matches_table(d, live_table()), 'nft-read')
        for _ in range(30):
            try:
                check(interfaces(d) == d['prefixes'], 'interface')
                r = default_route()
                break
            except Blocked:
                time.sleep(1)
        else:
            raise Blocked('route')
        check(r in (d['route'], preferred(d)), 'route-drift')
        check_rules()
        if r != preferred(d):
            change_route(preferred(d))
        selected(d)
        check(default_route() == preferred(d), 'route-read')


@contextlib.contextmanager
def control():
    path = RUNTIME / 'minigate-solo.provision.lock'
    fd = os.open(path, os.O_NOFOLLOW | os.O_CREAT | os.O_RDWR, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        os.close(fd)


def rollback(d, manual=False):
    if committed(d) and not manual:
        return 'confirmed'
    # Do not touch a changed rule set, gateway, unit or unknown user's files.
    names = []
    for name, data in units(d).items():
        f = UNITS / name
        if present(f):
            trusted(f)
            check(f.read_bytes() == data, 'foreign')
            names.append(name)
    table = live_table()
    if table is not None:
        check(matches_table(d, table), 'foreign')
    for name in reversed(names):
        run('systemctl', 'stop', name, optional=True, timeout=25)
    r = default_route()
    if r == preferred(d) and r != d['route']:
        change_route(d['route'])
        check(default_route() == d['route'], 'rollback-route')
    elif r != d['route']:
        # A third party changed routing. Never overwrite their newer route.
        raise Blocked('route-drift')
    if live_table() is not None:
        check(matches_table(d, live_table()), 'foreign')
        run('nft', 'delete', 'table', 'inet', TABLE, reason='rollback-nft')
    for name in names:
        run('systemctl', 'disable', name, optional=True)
        (UNITS / name).unlink()
    run('systemctl', 'daemon-reload', timeout=25)
    if present(pending_file(d)):
        pending_file(d).unlink()
    # Preserve the initial routing snapshot for the owner, never in the ZIP.
    archive = BASE.with_name(BASE.name + '.restored-' + d['tx'])
    check(not present(archive), 'foreign')
    BASE.rename(archive)
    return 'restored'


def stage(host, exit_ip, connection, tx, plan, source):
    check(TOKEN.fullmatch(tx) and re.fullmatch(r'[0-9a-f]{64}', plan), 'request')
    d = inspect(host, exit_ip, connection)
    check(digest(canonical(d)) == plan and 'route' in d, 'changed')
    if d.get('stale'):
        old = state()
        check(old['tx'] == d.pop('stale') and rollback(old) == 'restored', 'rollback')
        check(d == inspect(host, exit_ip, connection), 'changed')
    if d['package']:
        install_nft()
        d['package'] = False
        check(d == inspect(host, exit_ip, connection), 'changed')
    d.update(tx=tx, program=digest(source), deadline=int(time.monotonic()) + TIMEOUT)
    BASE.mkdir(mode=0o700)
    try:
        put(BASE / 'before.json', canonical(d))
        put(BASE / 'policy.py', source)
        put(pending_file(d), tx.encode())
        # The timer is independent of this connection and this process.
        run('systemd-run', '--quiet', '--unit=' + timer(d), '--on-active=' + str(TIMEOUT) + 's',
            '--timer-property=AccuracySec=1s', PYTHON, '-I', str(BASE / 'policy.py'),
            'expire', tx, reason='timer')
        check(active(timer(d) + '.timer'), 'timer')
        for name, data in units(d).items():
            put(UNITS / name, data)
        run('systemctl', 'daemon-reload', timeout=25, reason='services')
        owned(d)
        run('systemctl', 'enable', FIRE, ROUTE, timeout=25, reason='services')
        run('systemctl', 'start', FIRE, ROUTE, timeout=75, reason='services')
        verify_server(d)
        check(active(timer(d) + '.timer') and time.monotonic() < d['deadline'], 'timer')
        return {'status': 'staged', 'tx': tx}
    except BaseException:
        if present(BASE / 'policy.py'):
            check(rollback(d) == 'restored', 'rollback')
        else:
            BASE.rename(BASE.with_name(BASE.name + '.incomplete-' + tx))
        raise


def perform(args, source):
    if args in (['firewall'], ['route']):
        service(args[0])
        return {'status': 'active'}
    if args[0] == 'inspect' and len(args) == 4:
        d = inspect(*args[1:])
        if 'route' not in d:
            return d
        return {'status': 'plan', 'hash': digest(canonical(d)), 'nic': d['route']['dev'],
                'package': d['package'], 'seconds': TIMEOUT, 'stale': bool(d.get('stale'))}
    with control():
        if args[0] == 'stage' and len(args) == 6:
            return stage(*args[1:], source)
        d = state()
        if args == ['restore']:
            return {'status': rollback(d, True)}
        check(len(args) == 2 and args[1] == d['tx'], 'tx')
        action = args[0]
        if action == 'expire':
            return {'status': rollback(d)}
        if action in ('verify', 'confirm'):
            check(committed(d) or d['program'] == digest(source), 'owner')
            verify_server(d)
            if not committed(d):
                check(active(timer(d) + '.timer') and time.monotonic() < d['deadline'] and
                      d['boot'] == Path('/proc/sys/kernel/random/boot_id').read_text().strip(), 'expired')
                if action == 'verify':
                    return {'status': 'staged', 'tx': d['tx']}
                put(BASE / 'committed', d['tx'].encode())
                with contextlib.suppress(OSError, Blocked):
                    pending_file(d).unlink()
                    run('systemctl', 'stop', timer(d) + '.timer', optional=True)
            return {'status': 'confirmed', 'tx': d['tx']}
        raise Blocked('request')


def main():
    os.umask(0o077)
    os.environ.clear()
    os.environ.update(ENV)
    try:
        check(os.getuid() == os.geteuid() == 0, 'privilege')
        source = globals().get('SOURCE')
        if source is None:
            source = Path(__file__).read_bytes()
        result = perform(sys.argv[1:], source)
    except Blocked as e:
        print(json.dumps({'error': str(e)}), flush=True)
        sys.exit(1)
    except Exception:
        print('{"error":"incompatible"}', flush=True)
        sys.exit(1)
    print(json.dumps(result), flush=True)


if __name__ == '__main__':
    main()
