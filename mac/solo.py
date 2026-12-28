#!/usr/bin/python3 -I
"""Single Mac lifecycle. Only 'disconnect' may select the saved ordinary network."""
import os,sys,subprocess as sp,json,time,fcntl,hashlib,re,ipaddress,stat,socket,pwd,runpy,tempfile,contextlib,secrets,signal,plistlib,resource
from pathlib import Path
os.environ.clear()
os.environ.update(PATH='/usr/bin:/usr/sbin:/bin:/sbin',HOME='/var/root',LC_ALL='C')
os.umask(0o077)
resource.setrlimit(resource.RLIMIT_CORE,(0,0))
ROOT=Path('/Library/MiniGateSolo')
RUN=Path('/private/var/run')
PRIVATE=ROOT/'Private'
STATE=ROOT/'enabled'
STOP=ROOT/'stop'
RECHECK=ROOT/'recheck'
STATUS=RUN/'minigate-solo.status'
BACKUP=PRIVATE/'before.json'
LAN_PIN=PRIVATE/'windows-lan.json'
RENEW=PRIVATE/'renew'
ACTIVE=RUN/'minigate-solo.active'
SERVICE='system/local.minigate.solo'
LABEL='local.minigate.solo.plist'
SOLO='MiniGateSolo'
ORIGINAL='Automatic'
PY='/usr/bin/python3'
if os.getuid() or Path(__file__).resolve()!=ROOT/'solo.py':sys.exit(77)
os.chdir(ROOT)
pol=runpy.run_path(str(ROOT/'policy.py'))
trusted=pol['trusted']
if not trusted(ROOT,folder=True) or not trusted(PRIVATE,private=True,folder=True):sys.exit(76)
class Failure(Exception):pass
class LeaseFault(Failure):
    def __init__(self,reason,message):
        super().__init__(message)
        self.reason=reason
def require(ok,reason):
    if not ok:raise Failure(reason)
def atomic(path,body,mode=0o600):
    raw=body if isinstance(body,bytes) else json.dumps(body,ensure_ascii=False,separators=(',',':')).encode()
    fd,tmp=tempfile.mkstemp(dir=path.parent,prefix='.solo.')
    try:
        with os.fdopen(fd,'wb') as f:
            f.write(raw);os.fchmod(f.fileno(),mode);f.flush();os.fsync(f.fileno())
        os.replace(tmp,path)
    finally:Path(tmp).unlink(missing_ok=True)
def status(msg):
    atomic(STATUS,dict(stage=msg,time=int(time.time()),open=False),0o644)
def log(msg):
    p=PRIVATE/'events.log'
    if p.exists() and p.stat().st_size>450000:os.replace(p,PRIVATE/'events.prev')
    with p.open('a') as f:f.write(time.strftime('%FT%T%z')+' '+msg+'\n')
def mutex(which,timeout=0):
    fh=open(RUN/('minigate-solo.'+which+'.lock'),'a')
    end=time.monotonic()+timeout
    while True:
        try:fcntl.flock(fh,fcntl.LOCK_EX|fcntl.LOCK_NB);return fh
        except BlockingIOError:
            if time.monotonic()>=end:fh.close();raise Failure('上一次操作仍在结束，请稍后再试')
            time.sleep(.12)
def call(*args,timeout=12,ok=True,stdin=None):
    p=sp.run(args,stdout=sp.PIPE,stderr=sp.PIPE,timeout=timeout,input=stdin)
    if ok and p.returncode:raise Failure('无法完成本机操作（'+Path(args[0]).name+'，'+str(p.returncode)+'）')
    return p.stdout.decode('utf8','replace').strip()
def guard(mode):return call(PY,'-I',ROOT/'guard.py',mode,timeout=14)
def location():return call('networksetup','-getcurrentlocation')
def machine():return pol['verify_machine'](json.loads((ROOT/'machine.json').read_text()))
def validate():
    p=ROOT/'manifest.json'
    require(trusted(p),'缺少完整性清单')
    manifest=json.loads(p.read_text())
    expected=set(['Identity', 'Inventory', 'KeyBox', 'NodeBox', 'network.py', 'WebProbe', 'browser.js', 'cleanup.py', 'guard.py', 'guest.py', 'local.minigate.solo.plist', 'location', 'policy.py', 'release.py', 'runtime/psutil/__init__.py', 'runtime/psutil/_common.py', 'runtime/psutil/_ntuples.py', 'runtime/psutil/_psosx.py', 'runtime/psutil/_psposix.py', 'runtime/psutil/_psutil_osx.abi3.so', 'solo.py', 'Relay'])
    require(set(manifest)==expected,'组件清单不完整')
    for d in (ROOT/'runtime',ROOT/'runtime/psutil'):
        require(trusted(d,private=True,folder=True),'私有依赖目录异常')
    require({p.name for p in (ROOT/'runtime/psutil').iterdir()}=={Path(k).name for k in manifest if k.startswith('runtime/psutil/')},'进程组件目录不完整')
    for name,want in manifest.items():
        f=ROOT/name
        require(trusted(f) and hashlib.sha256(f.read_bytes()).hexdigest()==want,'单机版组件需要修复 · '+name)
    require((Path('/Library/LaunchDaemons')/LABEL).read_bytes()==(ROOT/LABEL).read_bytes(),'服务登记不符')
def ordinary_ready():
    require(location()==ORIGINAL,'请先切回原网络，并退出旧版整机网关')
    require(not Path('/Library/MiniGate/enabled').exists() and not Path('/Library/LaunchDaemons/local.minigate.lock.plist').exists(),'旧版保护尚在运行')
    require(not call('pfctl','-a','com.apple/000.MiniGate','-sr',ok=False),'旧版防火墙规则尚未撤销')
    require(not call('pfctl','-a',pol['ANCHOR'],'-sr',ok=False),'残留网络规则，请先点断开')
    require('anchor "com.apple/*" all' in call('pfctl','-sr'),'系统过滤规则布局不兼容')
    require(re.search(r'(?m)^\s*current entries\s+0\s*$',call('pfctl','-si')),'现有过滤状态非空，已取消连接')
    require(not call('pgrep','-x','Claude|claude',ok=False),'请先保存工作并退出已运行的 Claude')
def snapshot(m):
    require(m['UID']==os.stat('/dev/console').st_uid and m['User']==pwd.getpwuid(m['UID']).pw_name,'当前账户与安装账户不符')
    found=call('route','-n','get','default')
    dev=re.search(r'interface: (en[0-9]+)',found)
    gw=re.search(r'gateway: ([0-9.]+)',found)
    require(dev and gw and dev[1]==m['Nic'],'请连接 Wi-Fi，关闭其他 VPN 后再试')
    ip=call('ipconfig','getifaddr',dev[1])
    info=call('networksetup','-getinfo','Wi-Fi')
    mask=re.search(r'Subnet mask: ([0-9.]+)',info)
    require(mask and 'IP address: '+ip+'\n' in info+'\n','无法获取当前 Wi-Fi 掩码')
    m['WiFiDHCP']='DHCP Configuration' in info.splitlines()
    return pol['lan_snapshot'](m,ip,mask[1],gw[1])
def pair_wifi():
    require(not STATE.exists() and not BACKUP.exists() and not ACTIVE.exists(),'请先正常恢复直连')
    validate();ordinary_ready()
    m=snapshot(machine())
    request=json.loads(sys.stdin.buffer.read(512))
    require(set(request)=={'ip','adapter'},'配对信息无效')
    adapter=pol['hardware'](request['adapter'])
    require(adapter and pol['eligible'](m,request['ip']),'需要同一 Wi-Fi 上的 Windows 网卡与地址')
    observed=pol['neighbor'](m,adapter,call('/usr/sbin/arp','-anl','-i',m['Nic']))
    require(observed==request['ip'],'未在这台 Mac 的 Wi-Fi 邻居表中确认指定 Windows')
    pin=dict(adapter=adapter,pair=m['ID'],salt=secrets.token_hex(16))
    m.update(Management=False,PC=m['Gateway'],LanBinding=pol['digest'](pin))
    pol['verify_machine'](m)
    atomic(LAN_PIN,pin)
    atomic(ROOT/'machine.json',m,0o644)
    require(pol['binding_mac'](machine(),pol['read_snapshot'](LAN_PIN,limit=512))==adapter,'网卡登记读回异常')
    log('已核对并登记一台 Windows 的无线网卡')
    print('Windows 配对通过，下次保护时仅向该网卡对应的地址开放 SSH 与屏幕共享')
def provision(automatic=False):
    require(not any(x.exists() for x in (STATE,STOP,BACKUP,ACTIVE,PRIVATE/'ready')),'请先正常断开受控网络，保持直连后再配置')
    validate()
    require(location()==ORIGINAL,'请切回自动网络位置，退出其他整机网关')
    os.write(1,b'[MGS-NETWORK-INPUT]')
    data=sys.stdin.buffer.readline(24577) if automatic else sys.stdin.buffer.read(24577)
    require(len(data)<=24576 and not sys.stdin.isatty(),'网络配置输入不符')
    uid=os.stat('/dev/console').st_uid
    require(uid>=501,'请在当前登录账户配置')
    cfg=runpy.run_path(str(ROOT/'network.py'))
    try:
        request=json.loads(data)
        require(isinstance(request,dict),'输入格式错误')
        password=request.pop('AdminPassword','')
        require(isinstance(password,str) and 0<len(password.encode())<=1024,'请输入当前账户登录密码')
        call(ROOT/'Identity','verify',str(uid),stdin=password.encode())
        if automatic:
            require(password!=request.get('Password'),'请为 Mac 和服务器设置不同密码')
        del password,data
        approval=None
        if automatic:
            ordinary_ready()
            request,approval=cfg['review'](request,uid,ROOT,call,trusted,snapshot,machine)
            ordinary_ready()
        cfg['configure'](request,uid,ROOT,call,atomic,trusted,snapshot,machine,guard,approval,automatic)
        if automatic:
            try:
                start(quiet=True)
            except BaseException:
                (PRIVATE/'setup-intent.json').unlink(missing_ok=True)
                raise
            cfg['event']('started')
    except ValueError as e:
        if isinstance(e,cfg['SetupError']):raise Failure(str(e)) from None
        raise Failure('网络参数格式无效，未切换网络') from None
def check_timezone(m):
    require(os.path.realpath('/etc/localtime').endswith('/'+m['Zone']),'本机时区与配置不符，请在系统设置核对 '+m['Zone'])
    require(plistlib.loads(Path('/var/db/timed/Library/Preferences/com.apple.timed.plist').read_bytes()).get('TMAutomaticTimeZoneEnabled') is False,'请先在系统设置关闭自动设置时区')
def start(quiet=False):
    if STATE.exists():
        require(not STOP.exists(),'正在恢复原网络，请稍候')
        atomic(RECHECK,b'1');kick();print('已要求重新检查');return
    validate();ordinary_ready()
    m=snapshot(machine())
    check_timezone(m)
    require(not BACKUP.exists(),'上次网络恢复尚未完成，请点断开重试')
    atomic(ROOT/'machine.json',m,0o644)
    guard('check')
    call(ROOT/'Relay','--verify')
    known=SOLO in call('networksetup','-listlocations').splitlines()
    if known:require((PRIVATE/'location-owned').exists(),'同名网络位置并非本程序创建')
    call(ROOT/'location','rebind' if known else 'prepare',m['Nic'],m['Mac'],m['Mask'])
    atomic(PRIVATE/'location-owned',b'1')
    STOP.unlink(missing_ok=True);RECHECK.unlink(missing_ok=True);RENEW.unlink(missing_ok=True)
    atomic(BACKUP,{'original':ORIGINAL})
    status('正在关闭直连，准备独立隧道')
    atomic(STATE,b'1',0o644)
    try:
        guard('lock')
        call(ROOT/'location','activate')
        require(location()==SOLO,'受控网络尚未生效')
        status('已暂停国内直连，正在核验时区和网络')
        atomic(PRIVATE/'ready',b'1')
        log('连接请求已生效')
        journal('requested','blocked')
    finally:kick()
    if not quiet:print('正在建立单机隧道')
def kick():
    # The launchd job is also retried on crash while the marker exists.
    call('/bin/launchctl','kickstart',SERVICE,ok=False)
def route_ok(m):
    info=call('route','-n','get',m['Endpoint'],ok=False)
    return ('gateway: '+m['Gateway']+'\n' in info+'\n' and 'interface: '+m['Nic']+'\n' in info+'\n' and 'HOST' in info)
def restore_network(m):
    require(location() in (SOLO,ORIGINAL),'当前网络位置已由其他软件改变，请核对设置')
    if route_ok(m):
        call('route','-n','delete','-host',m['Endpoint'],m['Gateway'],ok=False)
    if BACKUP.exists():
        previous=json.loads(BACKUP.read_text())
        require(previous['original']==ORIGINAL,'无法确认原网络位置')
    if location()!=ORIGINAL:call('networksetup','-switchtolocation',ORIGINAL)
    require(location()==ORIGINAL,'原网络没有恢复，请重新断开')
def confirmed(m):
    uid=m['UID']
    require(uid==os.stat('/dev/console').st_uid and pwd.getpwuid(uid).pw_name==m['User'],'当前账户与配对账户不符')
    require(not sys.stdin.isatty(),'请从本机面板或恢复工具确认断开')
    # This second check cannot be skipped by cached administrator rights.
    os.write(1,b'[MGS-LOCAL-CHECK]')
    r=sp.run([ROOT/'Identity','verify',str(uid)],stdin=sys.stdin.buffer,stdout=sp.DEVNULL,stderr=sp.DEVNULL,timeout=15)
    require(r.returncode==0 and os.stat('/dev/console').st_uid==uid,'未通过本机登录密码验证，未切回直连')
    return uid
def resume_protection(m):
    # A failed transition never cancels protection. The original settings
    # remain in the backup until the authenticated final check succeeds.
    if not STATE.exists():return
    guard('lock')
    if location()!=SOLO:call(ROOT/'location','activate')
    STOP.unlink(missing_ok=True)
    kick()
def disconnect():
    if not STATE.exists() and not BACKUP.exists() and not ACTIVE.exists():
        print('单机网关已断开');return
    validate()
    m=machine()
    try:uid=confirmed(m)
    except Exception:
        journal('direct_denied');raise
    (PRIVATE/'setup-intent.json').unlink(missing_ok=True)
    checks=runpy.run_path(str(ROOT/'cleanup.py'))
    started=time.monotonic()
    def still_authorized():
        require(time.monotonic()-started<125 and os.stat('/dev/console').st_uid==uid,'验证超时或登录用户变更，请重新确认')
    def last_check():
        still_authorized()
        checks['no_more'](uid)
    closing=False
    try:
        # The protected network stays in place while the desktop,
        # web sessions, Code, helpers, sockets and launchd jobs are drained.
        report=checks['prepare'](uid)
        still_authorized()
        log('退出检查通过 · 网页 {tabs} · 进程 {processes} · 强制结束 {forced} · 原连接 {initialSockets}'.format(**report))
        checks['progress']('已清理，正在断开受保护连接并复查',0)
        atomic(STOP,b'1');closing=True
        status('相关进程已退出，正在复查')
        with mutex('daemon',22),mutex('watch',6),mutex('bridge',6):
            guard('shutdown')
            if ACTIVE.exists():
                saved=json.loads(ACTIVE.read_text())
                require(pol['canonical'](m,*saved),'过滤规则指纹异常，拒绝撤销未知规则')
                require(call('pfctl','-a',pol['ANCHOR'],'-sr')==saved[1].strip(),'过滤规则被其他进程更改')
            elif call('pfctl','-a',pol['ANCHOR'],'-sr'):raise Failure('发现未登记的过滤规则，需先核对')
            guard('lock')
            checks['certify'](uid)
            last_check()
            restore_network(m)
        # Automatic now exists behind an explicitly CLOSED filter.
        # A late restart, lost user session or failed audit re-arms the tunnel.
        checks['certify'](uid)
        runpy.run_path(str(ROOT/'guard.py'))['release'](last_check)
        require(not call('pfctl','-a',pol['ANCHOR'],'-sr'),'专用过滤规则仍在运行')
        STATE.unlink(missing_ok=True)
        closing=False
        (PRIVATE/'ready').unlink(missing_ok=True);BACKUP.unlink(missing_ok=True)
        RECHECK.unlink(missing_ok=True);STOP.unlink(missing_ok=True);RENEW.unlink(missing_ok=True)
        checks['REMEMBER'].unlink(missing_ok=True)
        checks['PEERS'].unlink(missing_ok=True)
        status('已断开，使用原来的 Wi-Fi');log('人工确认和密码校验通过，已恢复原网络')
        journal('direct_approved','direct')
        print('已复核网页、进程和连接，恢复原网络')
    except checks['Hold'] as e:raise Failure(str(e)+'。未切回直连。')
    finally:
        try:
            if closing:
                resume_protection(m)
                journal('direct_hold','blocked')
        finally:checks['finish']()
def stopped():
    return not STATE.exists() or STOP.exists()
def lane(m):
    if location()!=SOLO:
        call(ROOT/'location','activate')
    require(location()==SOLO,'受控位置异常，已阻止直连')
    info=call('networksetup','-getinfo',SOLO+' Wi-Fi')
    if 'IPv6: Off' not in info.splitlines():
        call('networksetup','-setv6off',SOLO+' Wi-Fi')
        time.sleep(.6)
    require('Router: (null)' in info.splitlines(),'受控 Wi-Fi 地址异常')
    if 'IP address: '+m['Mac'] not in info.splitlines():
        raise LeaseFault('address','受控 Wi-Fi 地址异常')
    if call('ipconfig','getifaddr',m['Nic'],ok=False)!=m['Mac']:
        raise LeaseFault('address','正在等待 Wi-Fi 链路')
    if not route_ok(m):
        call('route','-n','add','-host',m['Endpoint'],m['Gateway'],ok=False)
    if not route_ok(m):raise LeaseFault('route','入口专用路由尚未就绪')
def wifi_identity(m):
    """Detect a change of Wi-Fi profile without saving SSIDs, BSSIDs or scans."""
    if not m.get('LanBinding') or m.get('WiFiDHCP') is not True:return ''
    try:
        nic=m['Nic']
        interface=call('/sbin/ifconfig',nic,timeout=2)
        if 'status: active' not in interface:return ''
        addr=re.search(r'(?m)^\s*ether ([0-9a-f:]+)',interface)
        raw=call('/usr/sbin/scutil',stdin=('show State:/Network/Interface/'+nic+'/AirPort\nquit\n').encode(),timeout=2)
        profile=re.search(r'(?m)^\s*ProfileID : ([0-9a-fA-F]{64})\s*$',raw)
        if profile and int(profile[1],16):return 'profile-'+pol['digest'](profile[1])
        if addr and pol['hardware'](addr[1]):return 'adapter-'+pol['digest'](addr[1])
    except Exception:pass
    return ''
def auto_lease_key(m,profile):
    # The same hotspot can return with the same profile and a different subnet.
    # Require the existing paired DHCP enrollment and an associated interface.
    if (not m.get('LanBinding') or m.get('WiFiDHCP') is not True or stopped()
            or RECHECK.exists() or RENEW.exists() or (RUN/'minigate-solo.pause').exists()):return None
    try:
        if not pol['binding_mac'](m,pol['read_snapshot'](LAN_PIN,limit=512)):return None
        if 'status: active' not in call('/sbin/ifconfig',m['Nic'],timeout=2):return None
        return (m['ID'],m['Nic'],m['Mac'],m['Mask'],m['Gateway'],m['LanBinding'],profile)
    except Exception:return None

def note_lease_failure(state,m,profile,reason):
    if reason not in ('address','route','unreachable','tcp_timeout'):
        state.reset()
        return False
    key=auto_lease_key(m,profile)
    missing=False
    if key and reason=='tcp_timeout':
        # An upstream outage alone must not cycle DHCP. No active LAN probes.
        try:missing=pol['gateway_unresolved'](m,call('/usr/sbin/arp','-anl','-i',m['Nic'],timeout=2))
        except Exception:pass
    return state.observe(key,reason,missing,time.monotonic())

def request_auto_lease(state,m,profile,watch,started):
    # Recheck the machine under the control lock. The existing bridge lock,
    # watcher, short-lived DHCP filter and address validation remain mandatory.
    if not state.pending:return
    if not watch or watch.poll() is not None or watch_stalled(watch.pid,started):
        state.reset()
        return
    if state.consume(auto_lease_key(m,profile),time.monotonic()):
        request_renewal(m,automatic=True)
        with contextlib.suppress(OSError):log('受控链路连续不可达，自动重新取址')

def request_renewal(m,automatic=False):
    require(not stopped() and location()==SOLO and (PRIVATE/'ready').exists(),'请先连接境外网络')
    require(m.get('LanBinding') and m.get('WiFiDHCP') is True,'需要已配对并自动获取地址的 Wi-Fi')
    atomic(RENEW,dict(requested=time.time(),automatic=automatic));atomic(RECHECK,b'1')
    status('当前地址或网关连续不可达，正在保护下自动重新取址' if automatic else '换网中，正在保护下获取 Wi-Fi 地址')
def renew_wifi(m):
    """Called after the old relay/bridge exits and before any new permit.
    Temporary DHCP never changes the saved Automatic location. No DNS, route
    or other advertised option is copied into the persistent Solo service.
    """
    nic=m['Nic']
    require(location()==SOLO and not stopped() and RENEW.exists() and m.get('LanBinding') and m.get('WiFiDHCP') is True,'受保护换网条件不符')
    guard('lock')
    guard('shutdown')
    def still_closed(mode=''):
        saved=pol['read_snapshot'](ACTIVE)
        require(isinstance(saved,list) and len(saved)==2 and saved[0]==mode and pol['canonical'](m,mode,saved[1]),'换网保护规则不符')
        raw=call('pfctl','-a',pol['ANCHOR'],'-sr')
        require(raw==saved[1].strip() and 'Status: Enabled' in call('pfctl','-si'),'换网保护已失效')
        if not mode:require(not call('pfctl','-a',pol['ANCHOR'],'-t',pol['LAN_TABLE'],'-T','show'),'换网时局域网授权必须为空')
        require(location()==SOLO and not stopped(),'受控网络位置变化')
    still_closed()
    if route_ok(m):call('route','-n','delete','-host',m['Endpoint'],m['Gateway'],ok=False)
    status('保护中，正在向新 Wi-Fi 获取地址')
    candidate=None
    start_id=wifi_identity(m)
    try:
        atomic(RENEW,dict(inProgress=True,stamp=[time.time(),time.clock_gettime(time.CLOCK_MONOTONIC)]))
        guard('lease')
        still_closed('dhcp')
        call('/usr/sbin/ipconfig','set',nic,'DHCP',timeout=6)
        deadline=time.monotonic()+8
        got_offer=got_address=False
        while time.monotonic()<deadline:
            if stopped():raise Failure('已取消换网')
            packet=call('ipconfig','getpacket',nic,ok=False,timeout=2)
            actual=call('ipconfig','getifaddr',nic,ok=False,timeout=2)
            got_offer=got_offer or bool(packet)
            got_address=got_address or bool(actual)
            try:candidate=pol['dhcp_snapshot'](m,packet,actual)
            except ValueError:
                time.sleep(.35);continue
            break
        if candidate is None:
            raise Failure('Wi-Fi 未回复 DHCP 请求' if not got_offer else ('Wi-Fi 未分配本机地址' if not got_address else 'Wi-Fi 地址、掩码或路由器不合格'))
        end_id=wifi_identity(m)
        require(not start_id or not end_id or start_id==end_id,'取址时 Wi-Fi 再次变化，请重试')
        still_closed('dhcp')
        guard('lock')
        still_closed()
        call('ipconfig','set',nic,'MANUAL',candidate['Mac'],candidate['Mask'])
        call(ROOT/'location','rebind',nic,candidate['Mac'],candidate['Mask'])
        call(ROOT/'location','activate')
        for _ in range(20):
            info=call('networksetup','-getinfo',SOLO+' Wi-Fi',ok=False).splitlines()
            if ('Router: (null)' in info and 'IP address: '+candidate['Mac'] in info and
                    'Subnet mask: '+candidate['Mask'] in info and call('ipconfig','getifaddr',nic,ok=False)==candidate['Mac']):break
            time.sleep(.25)
        else:raise Failure('未能固定新 Wi-Fi 地址，请重试换网')
        still_closed()
        return candidate
    except Exception:
        # Never leave the temporary service as the operating profile.
        restore_static(m)
        raise
def commit_lease(m,candidate,watch):
    # renew_wifi has already pinned the candidate in SystemConfiguration.
    # A failed manifest-independent config write must restore the previous IP.
    try:
        stopchild(watch)
        atomic(ROOT/'machine.json',candidate,0o644)
    except Exception:
        restore_static(m)
        raise

def restore_static(m):
    guard('lock')
    nic=m['Nic']
    call('ipconfig','set',nic,'MANUAL',m['Mac'],m['Mask'],ok=False)
    call(ROOT/'location','rebind',nic,m['Mac'],m['Mask'])
    call(ROOT/'location','activate')
def relay_stalled(pid,started):
    # Detect a wedged relay even if the PID still exists. The independent PF
    # watcher and bridge expire their own permits sooner than this timer.
    now=time.monotonic()
    if now-started<13:return False
    try:
        beat=json.loads((RUN/'minigate-solo.relay').read_text())
        return not pol['process_alive'](beat,pid,time.time())
    except Exception:return True
def watch_stalled(pid,started):
    if time.monotonic()-started<13:return False
    try:
        beat=json.loads((RUN/'minigate-solo.guard').read_text())
        return beat['pid']!=pid or not pol['continuous'](*beat['stamp'],12)
    except Exception:return True
def stopchild(p):
    if p and p.poll() is None:
        p.terminate()
        try:p.wait(timeout=3)
        except sp.TimeoutExpired:p.kill();p.wait()

JOURNAL=PRIVATE/'security-v1.json'
ATTEMPT=RUN/'minigate-solo.attempt'
def journal(code,mode='unknown',m=None,metrics=None,**detail):
    """Single bounded file. All network and authentication decisions precede logging."""
    try:
        state='unknown'
        if m:
            output=call('/sbin/ifconfig',m['Nic'],ok=False,timeout=1)
            if 'status: active' in output:state='up'
            elif 'status: inactive' in output:state='down'
        entry=dict(code=code,at=int(time.time()),wifi=state,filter=mode)
        if metrics:entry.update({k:v for k,v in metrics.items() if k!='reason'})
        entry.update(detail)
        with mutex('journal',.25):
            data=pol['event_document'](pol['read_snapshot'](JOURNAL,limit=96*1024),entry)
            atomic(JOURNAL,data)
    except Exception:
        # A full disk, missing sample or concurrent writer cannot change a grant.
        pass
def dial_info(pid,opened):
    try:return pol['dial_measure'](pol['read_snapshot'](ATTEMPT,limit=768),pid,time.time(),opened)
    except Exception:return {}
def trace_failure(m,stage,why,pid,attempts,blocked):
    try:
        d=dial_info(pid,False)
        journal(pol['event_reason'](stage,why,d),'blocked' if blocked else 'unknown',m,d,retry=attempts)
    except Exception:pass

# No system-log reads on either the packet or the grant path. No persistent
# collector: a short, exact system predicate is used only near an incident.
_radio_worker=None
_last_radio=0
def request_radio(restored=False):
    global _radio_worker,_last_radio
    try:
        import threading
        now=time.monotonic()
        if _radio_worker and _radio_worker.is_alive():return
        if _last_radio and now-_last_radio<(4 if restored else 20):return
        def collect():
            try:
                info=pol['local_radio']()
                if info and not stopped():journal('radio',**info)
            except Exception:pass
        _last_radio=now
        _radio_worker=threading.Thread(target=collect,daemon=True)
        _radio_worker.start()
    except Exception:pass

def report_error(e):
    why=str(e) if isinstance(e,Failure) else '等待本地组件恢复 · '+type(e).__name__
    status(why+'，未恢复直连');log(why)
RECOVERY=RUN/'minigate-solo.recovery'
def record_recovery(event):
    if event:
        # Diagnostic output is not a policy input. Failed writes never delay isolation.
        try:atomic(RECOVERY,event,0o644)
        except OSError:pass

def isolate_child(child):
    # Even if PF verification fails we have to terminate the old process,
    # then retry installing closed rules before the next launch.
    try:guard('isolate')
    finally:stopchild(child)
    guard('lock')

def run():
    if STATE.exists() and STOP.exists():
        # If the authenticated controller died halfway through a transition,
        # skip direct mode and resume the protected location.
        try:
            with mutex('control',.4):
                if STATE.exists() and STOP.exists():
                    validate()
                    resume_protection(machine())
        except Failure:return
    if stopped():return
    with mutex('daemon'):
        if stopped():return
        # Never switch to Automatic from the watchdog, including on errors or reboot.
        watch=relay=None
        watch_started=0
        auto=pol['AutoLease']()
        recovery=pol['RecoveryState']()
        with contextlib.suppress(OSError):RECOVERY.unlink(missing_ok=True)
        # On boot, restore deny rules even before a GUI login or keychain is available.
        guard('isolate')
        journal('locked','blocked')
        attempts=0
        was_down=False
        last_scan=0
        failures=0
        account=None
        wifi='';pending_wifi='';last_link=0
        try:
            while not stopped():
                delay=5
                try:
                    with mutex('control',8):
                        if stopped():break
                        if not (PRIVATE/'ready').exists():
                            guard('lock');raise Failure('连接准备未完成，请主动断开后重试')
                        validate()
                        m=machine()
                        present=wifi_identity(m)
                        if wifi and present and wifi.split('-')[0]==present.split('-')[0] and wifi!=present and not RENEW.exists():
                            request_renewal(m)
                        if not wifi:wifi=present
                        request_auto_lease(auto,m,present,watch,watch_started)
                        if RENEW.exists():
                            # Revoke the previous /32 before acquiring an address.
                            RECHECK.unlink(missing_ok=True)
                            stopchild(relay);relay=None
                            # One attempt per request. Even a killed DHCP client must
                            # not repeatedly tear down the last usable protected link.
                            try:
                                with mutex('bridge',6):
                                    request=pol['read_snapshot'](RENEW,limit=256)
                                    if not isinstance(request,dict) or request.get('inProgress'):
                                        restore_static(m)
                                        raise Failure('上次换网被中断，已恢复受保护地址')
                                    atomic(RENEW,dict(inProgress=True))
                                    journal('dhcp_auto' if request.get('automatic') is True else 'dhcp_start')
                                    try:
                                        candidate=renew_wifi(m)
                                        commit_lease(m,candidate,watch)
                                    except Exception:
                                        journal('dhcp_failed',m=m);raise
                                    watch=None
                                    m=candidate
                                    guard('lock')
                                    journal('dhcp_ok','blocked',m)
                                    log('已更新受控 Wi-Fi 地址，准备重新核验')
                            finally:
                                auto.renewed(time.monotonic())
                                RENEW.unlink(missing_ok=True)
                                wifi=wifi_identity(m) or present;pending_wifi=''
                                guard('lock')
                        if not account:account=runpy.run_path(str(ROOT/'cleanup.py'))
                        if not watch or watch.poll() is not None:
                            guard('lock')
                            watch=sp.Popen([PY,'-I',ROOT/'guard.py','watch'],stdin=sp.DEVNULL)
                            watch_started=time.monotonic()
                            time.sleep(.3)
                        if watch_stalled(watch.pid,watch_started):
                            stopchild(watch)
                            guard('lock')
                            raise Failure('独立守护心跳中断，正在恢复')
                        require(watch.poll() is None,'独立守护未就绪')
                        guard('lock')
                        guard('shutdown')
                        # Consume a user retry under the control lock, including
                        # when lane() fails before a Relay can be started.
                        if RECHECK.exists():
                            auto.reset()
                            RECHECK.unlink(missing_ok=True)
                        try:lane(m)
                        except Failure as problem:
                            if str(problem)=='正在等待 Wi-Fi 链路' and not was_down:
                                journal('wifi_down','blocked',m)
                                was_down=True
                            raise
                        if was_down:
                            journal('wifi_up','blocked',m)
                            was_down=False
                        if stopped():break
                        with contextlib.suppress(OSError):ATTEMPT.unlink(missing_ok=True)
                        relay=sp.Popen([ROOT/'Relay'],stdin=sp.DEVNULL,stdout=sp.DEVNULL)
                        started=time.monotonic()
                        stalled=False
                    while not stopped() and not RECHECK.exists() and watch.poll() is None and relay.poll() is None:
                        if not recovery.ready:
                            sample=recovery.sample(pol['read_snapshot'](STATUS,private=False),
                                relay.pid,time.time(),time.clock_gettime(time.CLOCK_MONOTONIC))
                            record_recovery(sample)
                            if sample:
                                auto.reset()
                                journal('opened' if sample['phase']=='first' else 'restored','checked',m,
                                        dial_info(relay.pid,True),ms=sample['elapsed'],retry=attempts)
                                if attempts or sample['phase']=='restored':request_radio(True)
                                attempts=0
                        if time.monotonic()-last_link>2:
                            last_link=time.monotonic()
                            present=wifi_identity(m)
                            if present and (not wifi or present.split('-')[0]!=wifi.split('-')[0]):wifi=present
                            if present and present!=wifi:
                                if pending_wifi==present:
                                    break  # stop the relay before reacquiring the control lock
                                pending_wifi=present
                            else:pending_wifi=''
                        if time.monotonic()-last_scan>1.5:
                            last_scan=time.monotonic()
                            # A missed census never counts as permission to
                            # switch. A full new census is required on exit.
                            with contextlib.suppress(Exception):account['scan'](m['UID'])
                        if watch_stalled(watch.pid,watch_started):
                            status('独立守护心跳中断，准备重启');log('守护进程心跳失效')
                            stopchild(watch)
                            break
                        if relay_stalled(relay.pid,started):
                            stalled=True
                            status('本机转发心跳中断，准备重启');log('转发进程心跳失效')
                            break
                        time.sleep(.25)
                    if stopped():
                        stopchild(relay);relay=None;break
                    prior=pol['read_snapshot'](STATUS,private=False)
                    message=prior.get('stage','') if isinstance(prior,dict) else ''
                    why=pol['break_reason'](message,relay.poll(),watch.poll() is not None,stalled,RECHECK.exists(),bool(pending_wifi or RENEW.exists()))
                    event=recovery.interrupted(why,time.time(),time.clock_gettime(time.CLOCK_MONOTONIC))
                    isolated=False
                    pid=relay.pid
                    try:
                        isolate_child(relay)
                        isolated=True
                    finally:
                        relay=None
                        record_recovery(event)
                        if why!='recheck':attempts+=1
                        trace_failure(m,message,why,pid,attempts,isolated)
                    if stopped():break
                    # Only a failed pre-handshake dial of this isolated generation
                    # can request renewal. Never infer it from the journal or UI.
                    observation=dial_info(pid,False) if why=='link' and isolated else {}
                    reason=observation.get('reason')
                    category=pol['event_reason'](message,why,observation)
                    if category in ('ssh_timeout','ssh_heartbeat','ssh_closed','tcp_timeout','dns','exit','unreachable') and isolated:
                        with contextlib.suppress(Exception):request_radio()
                    if note_lease_failure(auto,m,present,reason):continue
                    if pending_wifi and not RECHECK.exists():continue
                    if RECHECK.exists():status('已收回许可，重新核验中')
                    elif watch.poll() is not None:status('守护进程中断，正在恢复')
                    else:
                        try:
                            if time.monotonic()-started>=60:failures=0
                            if why=='relay':delay=(.6,1.5,3,5)[min(3,failures)]
                            elif prior.get('open') is False and 0<=time.time()-prior.get('time',0)<7:
                                delay=pol['retry_delay'](message,failures)
                            notice=message if prior.get('open') is False and message else '隧道已停止，直连已阻断，正在重连'
                            hint=pol['failure_hint'](category,observation.get('issue'),attempts)
                            if hint:
                                notice=notice.split(' · 已阻断直连')[0]+' · '+hint
                            if attempts:
                                notice+=' · 第 '+str(attempts)+' 次 · '+str(round(delay,1))+' 秒后重试'
                            status(notice[:160])
                        except Exception:status('正在重新连接')
                except Exception as e:
                    if relay is not None:
                        with contextlib.suppress(Exception):isolate_child(relay)
                        relay=None
                        record_recovery(recovery.interrupted('link',time.time(),time.clock_gettime(time.CLOCK_MONOTONIC)))
                    if isinstance(e,LeaseFault):
                        if note_lease_failure(auto,m,present,e.reason):continue
                    else:auto.reset()
                    report_error(e)
                    if not isinstance(e,Failure) or str(e)!='正在等待 Wi-Fi 链路':
                        journal(pol['event_reason'](str(e) if isinstance(e,Failure) else '','link',{}))
                failures=min(3,failures+1)
                for _ in range(round(delay*5)):
                    if stopped() or RECHECK.exists():break
                    time.sleep(.2)
        finally:
            stopchild(relay)
            stopchild(watch)
            if STATE.exists() and not STOP.exists():
                with contextlib.suppress(Exception):guard('lock')
def main():
    mode=sys.argv[1] if len(sys.argv)==2 else ''
    if mode=='run':run();return
    with mutex('control',7):
        if mode=='connect':start()
        elif mode=='recheck':
            require(STATE.exists(),'请先连接');start()
        elif mode=='renew':
            validate();request_renewal(machine());kick();print('已请求受保护换网，完成后重新执行 11 项核验')
        elif mode=='pair-wifi':pair_wifi()
        elif mode=='disconnect':disconnect()
        elif mode=='configure':provision()
        elif mode=='seoul':provision(True)
        elif mode=='verify':
            validate();guard('check');call(ROOT/'Relay','--verify')
            print('单机版完整性及钥匙串配置合格')
        else:raise Failure('未知操作')
if __name__=='__main__':
    try:main()
    except Exception as e:
        why=str(e) if isinstance(e,Failure) else type(e).__name__
        log('操作未完成 · '+why)
        if sys.argv[1:]==['seoul']:print(json.dumps(dict(Kind='error',Message=why),ensure_ascii=False),flush=True)
        else:print(why,file=sys.stderr)
        sys.exit(1)

