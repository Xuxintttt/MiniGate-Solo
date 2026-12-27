"""Local Claude process accounting. Never compare a PID without its birth time."""
import os, sys, subprocess as sp, time, signal, fcntl, json, tempfile, contextlib, stat, re, ipaddress
from pathlib import Path

HOME=Path(__file__).resolve().parent
RUN=Path('/private/var/run')
REMEMBER=RUN/'minigate-solo.descendants'
PROGRESS=RUN/'minigate-solo.cleaning'
PEERS=RUN/'minigate-solo.peers'
class Hold(Exception):pass
def dependency():
    # Installed from the pinned macOS arm64 wheel. Isolated Python only.
    location=str(HOME/'runtime')
    sys.dont_write_bytecode=True
    if location not in sys.path:sys.path.insert(0,location)
    import psutil
    if psutil.__version__!='7.2.2' or Path(psutil.__file__).resolve().parent!=HOME/'runtime/psutil':
        raise Hold('进程检查组件不符')
    return psutil
def family(rows,tracked,uid):
    procs={}
    for line in rows.splitlines():
        pid,parent,owner,start,kind=map(int,line.split())
        if pid in procs or pid<1 or start<1 or not 0<=kind<=5:raise Hold('进程快照不完整')
        procs[pid]=(parent,owner,start,kind)
    if 1 not in procs:raise Hold('进程清单不可用')
    selected={}
    for pid,(parent,owner,start,kind) in procs.items():
        if pid==1 or kind==5:continue
        if kind in (1,2,3,4) or (pid,start) in tracked:
            selected[pid]=(start,kind if owner==uid else 4)
    while True:
        n=len(selected)
        for pid,(parent,owner,start,kind) in procs.items():
            if kind==5 or pid in selected or parent not in selected:continue
            if start<selected[parent][0]:continue
            # A different owner or uncertain identity can stop a release,
            # but never authorizes sending a signal.
            selected[pid]=(start,4 if owner!=uid or selected[parent][1]==4 else 0)
        if len(selected)==n:break
    return selected

def save(file,data,mode=0o600):
    fd,tmp=tempfile.mkstemp(dir=file.parent,prefix='.mgs-')
    try:
        with os.fdopen(fd,'wb') as f:
            f.write(json.dumps(data,ensure_ascii=False).encode());os.fchmod(f.fileno(),mode)
        os.replace(tmp,file)
    finally:Path(tmp).unlink(missing_ok=True)
def load():
    if not REMEMBER.exists():return set()
    s=REMEMBER.lstat()
    if s.st_uid!=0 or not stat.S_ISREG(s.st_mode) or s.st_mode & 0o077 or s.st_size>2097152:raise Hold('进程记录异常')
    return {tuple(entry) for entry in json.loads(REMEMBER.read_text())}
def scan(uid):
    with open(RUN/'minigate-solo.inventory.lock','a') as mux:
        fcntl.flock(mux,fcntl.LOCK_EX)
        psutil=dependency()
        before=set(psutil.pids())
        p=sp.run([HOME/'Inventory'],text=True,capture_output=True,timeout=4)
        if p.returncode:raise Hold('无法取得完整进程清单')
        covered={int(row.split()[0]) for row in p.stdout.splitlines()}
        for pid in (before.intersection(psutil.pids())-covered)-{0}:
            try:
                if psutil.Process(pid).status()!=psutil.STATUS_ZOMBIE:
                    raise Hold('进程清单存在无法确认的任务')
            except psutil.NoSuchProcess:pass
        tracked=load()
        result=family(p.stdout,tracked,uid)
        # Keep every observed descendant through orphaning or exec. Parent
        # names and argument strings never enter this root-only file.
        new={(pid,start) for pid,(start,kind) in result.items() if kind!=4}
        if new!=tracked:save(REMEMBER,sorted(new))
        return result
def progress(note,n):
    save(PROGRESS,dict(stage=note,count=n,time=int(time.time())),0o644)
def safe(items):
    if any(kind==4 for _,kind in items.values()):raise Hold('检测到身份不明或属于其他用户的 Claude 进程')
    if any(k<=1 or k in (os.getpid(),os.getppid()) for k in items):raise Hold('无法安全结束进程')
def identified(psutil,pid,start,uid):
    p=psutil.Process(pid)
    if abs(p.create_time()*1_000_000-start)>1000 or p.uids().effective!=uid or not p.is_running():
        raise Hold('进程身份已经变化，请再次检查')
    return p
def examine(uid):
    # Compare macOS libproc and psutil's recursive process tree. One also
    # supplies lineage for helpers reparented to launchd between snapshots.
    psutil=dependency()
    items=scan(uid);safe(items)
    peers=0
    for pid,(birth,kind) in list(items.items()):
        try:
            p=identified(psutil,pid,birth,uid)
            peers+=len(p.net_connections(kind='inet'))
            if kind in (1,3):
                for child in p.children(recursive=True):
                    if child.pid not in items and child.is_running():
                        later=scan(uid);safe(later)
                        if child.pid in later:items[child.pid]=later[child.pid]
        except psutil.NoSuchProcess:continue
        except psutil.AccessDenied:raise Hold('没有权限核对 Claude 进程和连接')
    return items,peers
def notify(uid,targets,signum):
    # Check the whole process tree again immediately before signalling each
    # remaining member. Never signal a group, another user or a recycled PID.
    if not targets:return
    psutil=dependency();pending=[]
    for pid,(start,kind) in targets.items():
        live=scan(uid);safe(live)
        if live.get(pid,(None,))[0]!=start:continue
        try:
            p=identified(psutil,pid,start,uid)
            if signum==signal.SIGTERM:p.terminate()
            elif signum==signal.SIGKILL:p.kill()
            else:raise Hold('不支持的退出方式')
            pending.append(p)
        except psutil.NoSuchProcess:pass
        except psutil.AccessDenied:raise Hold('残留进程未能安全结束')
    if pending:psutil.wait_procs(pending,timeout=.25)
def ask_quit(uid,items):
    for pid,(start,kind) in items.items():
        if kind!=1 or scan(uid).get(pid)!=(start,1):continue
        with contextlib.suppress(sp.TimeoutExpired):
            sp.run(['/bin/launchctl','asuser',str(uid),'/usr/bin/sudo','-n','-H','-u','#'+str(uid),'--',HOME/'Identity','quit',str(pid)],stdout=sp.DEVNULL,stderr=sp.DEVNULL,timeout=3)
    notify(uid,{pid:val for pid,val in items.items() if val[1]==3},signal.SIGTERM)
def inspect_family(uid):return examine(uid)[0]
def clear(uid,clock=time.monotonic,delay=time.sleep,inspect=inspect_family,request=ask_quit,send=notify,display=progress):
    first=clock();quiet=None;seen=set();grace=set();gentle=set();force=set()
    while clock()-first<21:
        items=inspect(uid);safe(items)
        if items:
            quiet=None
            identities={(p,v[0]) for p,v in items.items()};seen.update(identities)
            if len(seen)>256:raise Hold('后台进程持续重启')
            additions={p:v for p,v in items.items() if (p,v[0]) not in grace}
            if additions:
                display('保持网络保护，正在请求 Claude 正常退出',len(items))
                request(uid,additions);grace.update(identities)
            age=clock()-first
            if age>=11:
                rest={p:v for p,v in items.items() if (p,v[0]) not in force}
                display('正在结束已确认的残留进程',len(items))
                send(uid,rest,signal.SIGKILL);force.update(identities)
            elif age>=7:
                rest={p:v for p,v in items.items() if (p,v[0]) not in gentle}
                display('仍在保护网络，正在清理子进程',len(items))
                send(uid,rest,signal.SIGTERM);gentle.update(identities)
        else:
            if quiet is None:
                quiet=clock();display('正在复查 Claude 和子进程是否全部退出',0)
            elif clock()-quiet>=1.7:return len(seen),len(force)
        delay(.22)
    raise Hold('仍有 Claude 或子进程运行，未恢复直连')
def no_more(uid):
    if os.stat('/dev/console').st_uid!=uid:raise Hold('登录账户已变化')
    if scan(uid):raise Hold('发现重新启动的 Claude 或子进程')
def finish():
    PROGRESS.unlink(missing_ok=True)

def as_user(uid,*args,timeout=12):
    p=sp.run(['/bin/launchctl','asuser',str(uid),'/usr/bin/sudo','-n','-H','-u','#'+str(uid),'--',*args],text=True,capture_output=True,timeout=timeout)
    if p.returncode:raise Hold('无法取得当前登录会话的核验结果')
    return p.stdout
def browser_check(audit,close):
    keys={'browsers','held','unsupported','closed','remaining'}
    if set(audit)!=keys or any(type(v)!=int or v<0 for v in audit.values()):raise Hold('无法核对浏览器状态')
    if audit['unsupported']:raise Hold('发现不支持自动核对的浏览器，请按 ⌘0 查看范围，保存并退出该浏览器后重试')
    if audit['held']:raise Hold('浏览器状态变化或网页权限不足。请按 ⌘0 查看，保存并退出相关浏览器后重试')
    if audit['remaining'] or (not close and audit['closed']):raise Hold('仍有 Claude 网页，已保持保护')
    return audit
def browsers(uid,close=False):
    report=as_user(uid,'/usr/bin/osascript','-l','JavaScript',HOME/'browser.js','close' if close else 'inspect',timeout=45 if close else 12)
    return browser_check(json.loads(report),close)
def running_jobs(lines):
    # Only an active launchd job is classified as a running task.
    for line in lines.splitlines():
        fields=line.split()
        if len(fields)<3 or not fields[0].isdigit():continue
        label=fields[2].lower()
        if re.search(r'(^|[./:_-])(anthropic|claude|claudefordesktop|claudecode)([./:_-]|$)',label):return True
    return False
def jobs(uid):
    local=as_user(uid,'/bin/launchctl','list')
    system=sp.run(['/bin/launchctl','list'],capture_output=True,text=True,timeout=5,check=True).stdout
    if not local.strip() or not system.strip():raise Hold('后台服务清单不可用')
    if running_jobs(local) or running_jobs(system):raise Hold('系统仍有 Claude 后台任务运行，已保持保护')
def known_peers():
    if not PEERS.exists():return set()
    st=PEERS.lstat()
    if st.st_uid or st.st_size>65536 or st.st_mode&0o077 or not stat.S_ISREG(st.st_mode):raise Hold('网络检查记录异常')
    addresses=json.loads(PEERS.read_text())
    if not isinstance(addresses,list) or len(addresses)>1024:raise Hold('无法核对相关网络地址')
    return {str(ipaddress.IPv4Address(v)) for v in addresses}
def active_sockets(table,peers):
    if 'Local Address' not in table or 'Foreign Address' not in table:raise Hold('无法核对系统网络连接')
    for row in table.splitlines():
        a=row.split()
        if len(a)<6 or not a[0].startswith('tcp'):continue
        if a[5] in ('LISTEN','CLOSED','TIME_WAIT','LAST_ACK','FIN_WAIT_1','FIN_WAIT_2','CLOSING'):continue
        if a[4].rsplit('.',1)[0] in peers:return True
    return False
def network():
    # Match only peer addresses observed from protected, filtered DNS replies.
    # Shared addresses can delay exit. Never terminate unrelated software.
    peers=known_peers()
    tcp=sp.run(['/usr/sbin/netstat','-an','-p','tcp'],text=True,capture_output=True,timeout=5,check=True).stdout
    if active_sockets(tcp,peers):raise Hold('相关站点仍有网络连接，可能由浏览器共用。请稍后重试，不会强制退出其他浏览器')
def certify(uid):
    no_more(uid)
    browsers(uid)
    jobs(uid)
    network()
    no_more(uid)
def prepare(uid):
    progress('正在检查浏览器和后台任务，网络保持保护',0)
    targets,links=examine(uid)
    tabs=browsers(uid,True)
    if tabs['closed']:time.sleep(.8)
    browsers(uid)
    count,forced=clear(uid)
    progress('正在复核网页、进程、网络连接和后台服务',0)
    certify(uid)
    return dict(processes=count,forced=forced,tabs=tabs['closed'],initialSockets=links)

