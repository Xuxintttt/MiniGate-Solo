#!/usr/bin/python3 -I
"""Fresh install only. Verify the complete package without privileges.
Send a verified snapshot over stdin, never re-open user files from sudo.
"""
import contextlib
import ctypes
import hashlib
import io
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import stat
import struct
import subprocess as sp
import sys
import tempfile
import time
import zipfile

VERSION = '4.7.0'
APP = Path('/Applications/MiniGate Solo.app')
ACTIONS = Path('/Library/MiniGatePanelActions')
HOME = Path('/Library/MiniGateSolo')
JOBS = Path('/Library/LaunchDaemons')
SERVICE = 'local.minigate.solo'
ACTION = 'local.minigate.panel-actions'
PLIST = ACTION + '.plist'
GATEWAY = SERVICE + '.plist'
BINARY = 'MacOS/MiniGate Solo'
PANEL_FILES = (BINARY, 'Info.plist', 'Resources/AppIcon.icns', '_CodeSignature/CodeResources')
EXECUTABLES = {'Identity', 'Inventory', 'KeyBox', 'NodeBox', 'Relay', 'WebProbe', 'location'}
RUNTIME = EXECUTABLES | {'browser.js', 'cleanup.py', 'guard.py', 'guest.py', GATEWAY,
                         'network.py', 'policy.py', 'release.py', 'solo.py'}
RUNTIME |= {'runtime/psutil/' + name for name in (
    '__init__.py', '_common.py', '_ntuples.py', '_psosx.py', '_psposix.py', '_psutil_osx.abi3.so')}
STAGE = {'Panel.zip', 'PanelActions', PLIST, 'install.py', 'panel.py', 'Disconnect.command'}
STAGE |= {'Runtime/' + name for name in RUNTIME | {'manifest.json'}}
REQUIRED = STAGE | {'first-install.py', 'README.txt', 'SERVER.md', 'THIRD_PARTY.md',
                    'LOCATION.md',
                    'licenses/psutil/LICENSE', 'licenses/Go/LICENSE', 'licenses/Cage-exitpolicy/LICENSE',
                    'licenses/Cage-exitpolicy/data/LICENSE'}
LIMIT = 64 * 1024 * 1024
ENV = {'PATH': '/usr/bin:/bin:/usr/sbin:/sbin', 'LC_ALL': 'C'}


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def sha(raw):
    return hashlib.sha256(raw).hexdigest()


def load_file(path):
    require(path.is_file() and not path.is_symlink() and 0 < path.stat().st_size <= LIMIT,
            '组件缺失或不是常规文件 · ' + path.name)
    return path.read_bytes()


def read_package(root, pin):
    manifest = load_file(root / 'SHA256SUMS')
    require(sha(manifest) == pin, '安装清单已变化，请重新获取完整压缩包。')
    parts = {}
    total = 0
    for line in manifest.decode('ascii').splitlines():
        digest, sep, name = line.partition('  ')
        license_file = re.fullmatch(r'licenses/(?:[A-Za-z0-9_@.+-]+/)+(?:LICENSE(?:\.txt)?|NOTICE)', name)
        require(sep and name not in parts and (name in REQUIRED or license_file)
                and not {'.', '..'}.intersection(name.split('/')), '安装清单异常')
        path = root / name
        require(path.resolve() == path, '拒绝读取链接')
        data = load_file(path)
        require(sha(data) == digest, '组件校验失败 · ' + name)
        total += len(data)
        require(total < LIMIT, '组件总量超限')
        parts[name] = data
    require(REQUIRED.issubset(parts), '安装包缺少组件或许可证。')
    return parts


def validate(parts):
    require(STAGE.issubset(parts), '缺少安装组件')
    pins = json.loads(parts['Runtime/manifest.json'])
    require(set(pins) == RUNTIME, '运行清单异常')
    for name, digest in pins.items():
        data = parts['Runtime/' + name]
        require(sha(data) == digest, '运行组件校验失败 · ' + name)
        if name.endswith('.py'):
            compile(data, name, 'exec')
    action = plistlib.loads(parts[PLIST])
    gate = plistlib.loads(parts['Runtime/' + GATEWAY])
    require(action['Label'] == ACTION and action['ProgramArguments'] == [(ACTIONS / 'PanelActions').as_posix()]
            and action['Sockets']['Actions']['SockPathName'] == (ACTIONS / 'action.sock').as_posix()
            and gate['Label'] == SERVICE
            and gate['ProgramArguments'] == ['/usr/bin/python3', '-I', (HOME / 'solo.py').as_posix(), 'run'],
            '后台服务登记异常')
    prefix = APP.name + '/Contents/'
    with zipfile.ZipFile(io.BytesIO(parts['Panel.zip'])) as archive:
        entries = [item for item in archive.infolist() if not item.is_dir()]
        require(sorted(item.filename for item in entries) == sorted(prefix + name for name in PANEL_FILES)
                and all(0 < item.file_size < 24_000_000 for item in entries), '面板文件异常')
        panel = {name: archive.read(prefix + name) for name in PANEL_FILES}
    info = plistlib.loads(panel['Info.plist'])
    require(info['CFBundleIdentifier'] == 'local.minigate.solo.panel'
            and info['CFBundleShortVersionString'] == VERSION
            and info['CFBundleExecutable'] == 'MiniGate Solo', '面板版本不匹配')
    return panel


def run(*argv, check=True):
    result = sp.run(argv, stdin=sp.DEVNULL, capture_output=True, timeout=60, env=ENV)
    require(not check or not result.returncode, '系统命令未通过 · ' + Path(argv[0]).name)
    return result


def output(*argv):
    return run(*argv).stdout.decode('utf8').strip()


def put(path, data, mode=0o644):
    path.parent.mkdir(mode=0o755, parents=True, exist_ok=True)
    with path.open('xb') as out:
        out.write(data)
    path.chmod(mode)
    require(path.read_bytes() == data, '写入校验失败 · ' + path.name)


def compatibility(raw, name):
    """Validate the native deployment target, independent of the build host."""
    error='需要兼容 macOS 14 的通用 Apple 芯片组件 · ' + name
    require(len(raw)>=32, error)
    magic, cpu, sub, kind, count, length = struct.unpack_from('<6I',raw)
    require(magic==0xfeedfacf and cpu==0x0100000c and sub==0 and
            kind in (2,6,8) and 0<count<=4096 and length<=len(raw)-32, error)
    offset=32
    targets=[]
    for _ in range(count):
        require(offset+8<=32+length,error)
        cmd,size=struct.unpack_from('<II',raw,offset)
        require(size>=8 and size%8==0 and offset+size<=32+length,error)
        if cmd==0x32: # LC_BUILD_VERSION
            require(size>=24,error)
            platform_id,minimum=struct.unpack_from('<II',raw,offset+8)
            require(platform_id==1,error)
            targets.append(minimum)
        if cmd==0x24: # LC_VERSION_MIN_MACOSX
            require(size>=16,error)
            targets.append(struct.unpack_from('<I',raw,offset+8)[0])
        offset+=size
    require(offset==32+length and len(targets)==1 and 0<targets[0]<=0x000e0000,error)
    return targets[0]


def native_checks(parts, panel):
    components={'MiniGate Solo':panel[BINARY], 'PanelActions':parts['PanelActions']}
    for name in sorted(EXECUTABLES | {n for n in RUNTIME if n.endswith('.so')}):
        components[name]=parts['Runtime/'+name]
    return {name:compatibility(raw,name) for name, raw in components.items()}


def stage(parts, work, uid):
    # work is always a new private directory. No archive paths become destinations.
    panel = validate(parts)
    native_checks(parts, panel)
    app, control, runtime = (work / p.name for p in (APP, ACTIONS, HOME))
    for name, data in panel.items():
        put(app / 'Contents' / name, data, 0o755 if name == BINARY else 0o644)
    put(control / 'PanelActions', parts['PanelActions'], 0o755)
    put(control / 'Owner.uid', (str(uid) + '\n').encode('ascii'))
    backup = control / 'Backup'
    backup.mkdir(mode=0o700)
    put(backup / 'Installed.sha256', sha(panel[BINARY]).encode('ascii'), 0o600)
    for name, src in [('Update.zip', 'Panel.zip'), ('Original.zip', 'Panel.zip'), ('panel.py', 'panel.py')]:
        put(backup / name, parts[src], 0o600)
    for name in sorted(RUNTIME | {'manifest.json'}):
        mode = 0o644
        if name in EXECUTABLES:
            mode = 0o755 if name in ('Identity', 'WebProbe') else 0o700
        put(runtime / name, parts['Runtime/' + name], mode)
    put(runtime / 'Disconnect.command', parts['Disconnect.command'], 0o755)
    (runtime / 'Private').mkdir(mode=0o700)
    put(runtime / 'Private/probe', os.urandom(32), 0o600)
    for path in work.rglob('*'):
        if path.is_dir():
            private = path in (runtime / 'runtime', runtime / 'runtime/psutil', runtime / 'Private', backup)
            path.chmod(0o700 if private else 0o755)
    put(work / PLIST, parts[PLIST])
    put(work / GATEWAY, parts['Runtime/' + GATEWAY])
    for binary in sorted(EXECUTABLES):
        run('/usr/bin/codesign', '--verify', '--strict', runtime / binary)
    run('/usr/bin/codesign', '--verify', '--deep', '--strict', '-R=identifier "local.minigate.solo.panel"', app)
    run('/usr/bin/codesign', '--verify', '--strict', '-R=identifier "' + ACTION + '"', control / 'PanelActions')
    identity = run('/usr/bin/codesign', '-dvvv', app)
    cdhash = re.search(rb'(?m)^CDHash=([a-f0-9]{40})$', identity.stderr + identity.stdout)
    require(cdhash and (cdhash[1] in parts['PanelActions'] or
                        cdhash[1].decode().encode('utf-16le') in parts['PanelActions']),
            '命令服务与本次面板签名不匹配')


def check_machine(uid, network=True):
    require(platform.machine() == 'arm64' and int(platform.mac_ver()[0].split('.')[0]) >= 14
            and sys.version_info >= (3, 9), '需要 Apple 芯片、macOS 14 或更高版本及 Apple 命令行工具。')
    require(501 <= uid <= 1_000_000 and os.stat('/dev/console').st_uid == uid,
            '请在本机管理员的桌面操作。')
    for path in (HOME, ACTIONS, APP, JOBS / PLIST, JOBS / GATEWAY, Path('/Library/MiniGate/enabled'),
                 Path('/private/var/run/minigate-solo.active')):
        require(not os.path.lexists(path), '已有安装或服务，请勿覆盖 · ' + str(path))
    for label in (SERVICE, ACTION):
        require(run('/bin/launchctl', 'print', 'system/' + label, check=False).returncode,
                '已有同名服务，请勿覆盖。')
    if not network:
        return
    require(output('/usr/sbin/networksetup', '-getcurrentlocation') == 'Automatic',
            '请检查原网络位置，首次安装要求 Automatic。')
    info = output('/usr/sbin/networksetup', '-getinfo', 'Wi-Fi')
    require(re.search(r'(?m)^IP address: [0-9.]+$', info) and re.search(r'(?m)^Router: [0-9.]+$', info),
            '请连接具有 IPv4 和路由器地址的 Wi-Fi。')
    claude = Path('/Applications/Claude.app')
    signed = 'anchor apple generic and identifier "com.anthropic.claudefordesktop" and certificate leaf[subject.OU] = "Q6L2SF6YDW"'
    require(claude.is_dir() and not claude.is_symlink() and
            run('/usr/bin/codesign', '--verify', '--strict', '--deep', '-R=' + signed,
                claude, check=False).returncode == 0, '请先将签名完整的官方 Claude.app 安装到应用程序目录。')


def workspace(created, prepare):
    require(os.getuid() != 0, '请使用普通账户准备目录。')
    base = Path.home() / 'Library/Application Support/MiniCage'
    native = base / 'Native'
    for path in [base, native] + [native / key for key in ('Work', 'Profile', 'Config', 'tmp')]:
        require(path.resolve() == path, '工作区不能包含符号链接。')
        if not os.path.lexists(path):
            if not prepare:
                continue
            path.mkdir(0o700)
            created.append(path)
        st = path.lstat()
        require(st.st_uid == os.getuid() and stat.S_ISDIR(st.st_mode) and not (st.st_mode & 0o077)
                and ' allow ' not in output('/bin/ls', '-lde', path), '请检查已有工作区的权限 · ' + path.name)


def move_new(src, dst):
    # RENAME_EXCL on Darwin. An object that appeared since preflight wins.
    move = ctypes.CDLL(None, use_errno=True).renamex_np
    move.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
    if move(os.fsencode(src), os.fsencode(dst), 4):
        raise OSError(ctypes.get_errno(), '无法独占放置组件 · ' + dst.name)


def publish(work, uid):
    moved, jobs = [], []
    try:
        def place(dst):
            src = work / dst.name
            before = src.lstat()
            move_new(src, dst)
            moved.append((src, dst, before))
            require(os.path.samestat(before, dst.lstat()), '安装路径变化，已中止。')
        for dst in (ACTIONS, HOME, JOBS / GATEWAY, JOBS / PLIST):
            place(dst)
        for name in (GATEWAY, PLIST):
            run('/bin/launchctl', 'bootstrap', 'system', JOBS / name)
            jobs.append('system/' + name[:-6])
            run('/bin/launchctl', 'print', jobs[-1])
        sock = ACTIONS / 'action.sock'
        for _ in range(80):
            if sock.exists():
                break
            time.sleep(.1)
        require(sock.exists() and stat.S_ISSOCK(sock.lstat().st_mode) and sock.lstat().st_uid == 0,
                '面板命令服务未就绪。')
        require(os.stat('/dev/console').st_uid == uid, '登录账户已切换。')
        place(APP)
        run('/usr/bin/codesign', '--verify', '--strict', '--deep', APP)
    except BaseException:
        # Roll back only our own inode(s), never an existing installation.
        if os.path.lexists(HOME / 'enabled') or os.path.lexists(HOME / 'machine.json'):
            raise RuntimeError('已有网络配置，已停止回退，请保留当前文件并检查。')
        for label in reversed(jobs):
            if not run('/bin/launchctl', 'print', label, check=False).returncode:
                run('/bin/launchctl', 'bootout', label)
        for src, dst, before in reversed(moved):
            require(os.path.samestat(before, dst.lstat()), '目录归属变化，已停止回退。')
            move_new(dst, src)
        raise


def install(snapshot):
    require(os.getuid() == os.geteuid() == 0, '需要本机管理员授权。')
    uid = int(os.environ['SUDO_UID'])
    os.environ.clear()
    os.environ.update(ENV, HOME='/var/root')
    os.chdir('/')
    os.umask(0o077)
    for folder in (HOME.parent, JOBS, APP.parent):
        st = folder.lstat()
        require(stat.S_ISDIR(st.st_mode) and st.st_uid == 0 and not (st.st_mode & 2),
                '系统安装目录权限异常。')
    with zipfile.ZipFile(io.BytesIO(snapshot)) as archive:
        parts = {name: archive.read(name) for name in STAGE}
        setup = archive.read('setup')
        require(setup in (b'network',b'privacy'),'安装选项无效')
        network = setup == b'network'
    with tempfile.TemporaryDirectory(prefix='.minigate-', dir='/Library') as temp:
        work = Path(temp)
        stage(parts, work, uid)
        check_machine(uid, network=network)
        publish(work, uid)
    print('已安装并核对面板、网关和命令服务。尚未切换网络。')


# The payload contains only the already verified bytes. sudo reads the password
# from the controlling terminal, never from this pipe or via an argument.
BOOT = """
import hashlib, io, sys, zipfile
raw=sys.stdin.buffer.read(67108865)
if len(raw)>67108864 or hashlib.sha256(raw).hexdigest()!=sys.argv[1]:
    raise SystemExit('安装快照校验失败')
with zipfile.ZipFile(io.BytesIO(raw)) as archive:
    code=archive.read('first-install.py')
scope={'__name__':'_verified_installer'}
exec(compile(code,'first-install.py','exec'),scope)
try:
    scope['install'](raw)
except Exception as e:
    raise SystemExit('安装失败，请检查系统服务。'+str(e))
"""


def main(args):
    require(args in ([], ['--check'], ['--preflight'], ['--preflight-privacy']), '可选参数为 --check、--preflight 或 --preflight-privacy。')
    uid = os.getuid()
    require(uid != 0, '请以当前登录用户启动 first-install.command。')
    os.umask(0o077)
    parts = read_package(Path(__file__).resolve().parent, MANIFEST_SHA)
    with tempfile.TemporaryDirectory() as temp:
        stage(parts, Path(temp), uid)
    print('面板、命令服务、运行组件和安装清单已核对。', flush=True)
    if args == ['--check']:
        return
    require('admin' in output('/usr/bin/id', '-Gn').split(), '当前登录用户需要本机管理员权限。')
    check_machine(uid, network=args == ['--preflight'])
    created = []
    workspace(created, False)
    print('新机条件检查通过。')
    if args in (['--preflight'],['--preflight-privacy']):
        return
    print('将安装 MiniGate Solo 4.7.0、本机后台服务并创建专用工作目录。')
    print('1  安装并进入网络配置，检查 Wi-Fi 和官方 Claude。')
    print('2  安装后先用定位隐私，无需配置服务器。两项均安装完整 Solo 和配套服务。')
    choice = input('输入 1 或 2 确认安装，其他输入取消 > ').strip()
    if choice not in ('1', '2'):
        return
    network = choice == '1'
    if network:
        check_machine(uid)
    snapshot = io.BytesIO()
    with zipfile.ZipFile(snapshot, 'w') as archive:
        archive.writestr('setup', b'network' if network else b'privacy')
        for name in sorted(STAGE | {'first-install.py'}):
            archive.writestr(name, parts[name])
    raw = snapshot.getvalue()
    require(len(raw) < LIMIT, '安装快照过大')
    try:
        workspace(created, True)
        result = sp.run(['/usr/bin/sudo', '-k', '--', '/usr/bin/python3', '-I', '-B', '-c',
                         BOOT, sha(raw)], input=raw, cwd='/')
        require(not result.returncode, '安装未完成。')
    except BaseException:
        if not os.path.lexists(HOME):
            for path in reversed(created):
                with contextlib.suppress(OSError):
                    path.rmdir()
        raise
    if sp.run(['/usr/bin/open', str(APP), '--args', '--network-setup' if network else '--location']).returncode:
        print('安装已完成，请从应用程序打开 MiniGate Solo。')


if __name__ == '__main__':
    try:
        main(sys.argv[1:])
    except (Exception, KeyboardInterrupt) as exc:
        raise SystemExit('未完成 · ' + str(exc))
