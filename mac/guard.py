#!/usr/bin/python3 -I
# Root component. No external IP dials, configuration files or shell commands accepted from the client.
import os,sys,subprocess as sp,re,fcntl,socket,select,struct,time,json,tempfile,signal,hashlib,threading
from pathlib import Path
import plistlib, runpy, pwd, secrets
os.environ.clear()
os.environ.update(PATH='/usr/bin:/usr/sbin:/bin:/sbin',LC_ALL='C',HOME='/var/root')
os.umask(0o077)
if os.getuid()!=0:sys.exit(77)
ROOT=Path(__file__).resolve().parent
VAR=Path('/private/var/run')
pol=runpy.run_path(str(ROOT/'policy.py'))
trusted=pol['trusted']
if not trusted(ROOT,folder=True) or not trusted(ROOT/'machine.json'):sys.exit(75)
D=pol['verify_machine'](json.loads((ROOT/'machine.json').read_text()))
ANCHOR=pol['ANCHOR']
SOURCE=pol['SOURCE']
DNS=pol['DNS']
LOCAL=D['Mac'];PEER=D['PC'];NIC=D['Nic']
USER=pwd.getpwuid(D['UID'])
if USER.pw_name!=D['User']:sys.exit(75)
PANEL=Path(USER.pw_dir)/'Library/Application Support/MiniCage'
STATUS=VAR/'minigate-solo.status'
TOKEN=VAR/'minigate-solo.pftoken'
ACTIVE=VAR/'minigate-solo.active'
PAUSE=VAR/'minigate-solo.pause'
PULSE=VAR/'minigate-solo.pulse'
FENCE=VAR/'minigate-solo.fence'
HEALTH=VAR/'minigate-solo.guard'
RECEIPT=VAR/'minigate-solo.receipt'
LAST_DENIAL=VAR/'minigate-solo.last-denial'
LAN=VAR/'minigate-solo.lan'
LAN_PIN=ROOT/'Private/windows-lan.json'
DISCOVERY_PIN=ROOT/'Private/vnc-discovery.json'
RENEW=ROOT/'Private/renew'
TABLE=pol['LAN_TABLE']
def discovery_secret():
    try:
        if not trusted(ROOT/'Private',private=True,folder=True):return b''
        return pol['discovery_key'](D,pol['read_snapshot'](LAN_PIN,limit=512),
                                    pol['read_snapshot'](DISCOVERY_PIN,limit=512))
    except Exception:return b''
# The machine file cannot enable discovery. A separate root-private enrollment
# bound to the current Windows pin is required. Do not persist this field.
D['_vnc_discovery']=bool(discovery_secret())
class Locator:
    """One nonblocking batch outside the PF lock. Never changes a permit."""
    def __init__(self):
        self.sock=None
        self.seen={}
    def close(self):
        if self.sock:
            try:self.sock.close()
            except OSError:pass
            self.sock=None
    def poll(self,enabled):
        try:
            key=discovery_secret() if enabled and D['_vnc_discovery'] else b''
            if not key or paused() or RENEW.exists():
                self.close()
                return
            if not self.sock:
                s=self.sock=socket.socket(socket.AF_INET,socket.SOCK_DGRAM)
                # Darwin IP_BOUND_IF. No reuse, no IPv6, no routed replies.
                s.setsockopt(socket.IPPROTO_IP,getattr(socket,'IP_BOUND_IF',25),socket.if_nametoindex(NIC))
                s.setsockopt(socket.IPPROTO_IP,socket.IP_TTL,1)
                s.setsockopt(socket.SOL_SOCKET,socket.SO_DONTROUTE,1)
                s.setsockopt(socket.SOL_SOCKET,socket.SO_RCVBUF,16384)
                s.setblocking(False)
                s.bind(('',pol['DISCOVERY_SERVER']))
            for _ in range(16):
                try:query,(src,port)=self.sock.recvfrom(65)
                except BlockingIOError:return
                reply=pol['discovery_reply'](D,key,src,port,query,int(time.time()),self.seen)
                if reply:
                    if not paused() and not RENEW.exists():self.sock.sendto(reply,(src,port))
                    return
        except Exception:
            # A busy port or absent interface must not block the independent guard.
            self.close()
def stamp():
    return [time.time(),time.clock_gettime(time.CLOCK_MONOTONIC)]
def read(path):
    data=pol['read_snapshot'](path,private=path!=STATUS)
    if path==ACTIVE:return data if isinstance(data,list) else {}
    return data if isinstance(data,dict) else {}
def fresh(st,ttl):
    try:return pol['continuous'](*st['stamp'],ttl)
    except Exception:return False
def guard_alive():
    return fresh(pol['guard_health'](HEALTH),4.5)
def epoch():
    try:return FENCE.read_text()
    except FileNotFoundError:return ''
def paused():
    return (ROOT/'stop').exists() or not (ROOT/'enabled').exists()
def revision():
    try:return (ROOT/'recheck').lstat().st_mtime_ns
    except FileNotFoundError:return 0
PF='/sbin/pfctl'
def cmd(*args,stdin=None,ok=True):
    p=sp.run(args,text=True,input=stdin,stdout=sp.PIPE,stderr=sp.PIPE,timeout=5)
    if ok and p.returncode: raise RuntimeError('command %s: %s'%(args[0],p.stderr[:180]))
    return p.stdout
def put(path,content,mode=0o600):
    fd,temp=tempfile.mkstemp(prefix='mini.',dir=str(VAR))
    with os.fdopen(fd,'w') as f: f.write(content)
    os.chmod(temp,mode)
    os.replace(temp,path)
def lock(name):
    f=open(VAR/('minigate-solo.'+name+'.lock'),'a')
    fcntl.flock(f,fcntl.LOCK_EX | fcntl.LOCK_NB)
    return f
def rules_lock():
    for _ in range(80):
        try:return lock('rules')
        except BlockingIOError:time.sleep(.05)
    raise RuntimeError('PF update is busy')
def pftext(tun=''):return pol['rules'](D,tun)
def acquiring():
    permit=pol['read_snapshot'](RENEW,limit=256)
    return (not paused() and D.get('WiFiDHCP') is True and bool(D.get('LanBinding'))
            and isinstance(permit,dict) and permit.get('inProgress') is True and fresh(permit,12))
def lan_peer():
    if not D.get('LanBinding') or RENEW.exists() or (ROOT/'stop').exists():return ''
    try:
        pin=pol['binding_mac'](D,pol['read_snapshot'](LAN_PIN,limit=512))
        if not pin:return ''
        # Reading this interface's numeric ARP cache never sends a packet.
        neighbors=sp.run(['/usr/sbin/arp','-anl','-i',NIC],capture_output=True,text=True,timeout=.8,check=True).stdout
        return pol['neighbor'](D,pin,neighbors)
    except Exception:return ''
def lan_readback(ip):
    return pol['lan_table_ok'](D,ip,cmd(PF,'-a',ANCHOR,'-t',TABLE,'-T','show'))
def lan_store(ip):
    put(LAN,json.dumps(dict(mac=LOCAL,peer=ip,time=int(time.time()))),0o644)
def lan_verify(refresh=False):
    # Called under the same exclusive lock as PF rule loads. A substituted
    # address or prefix is a policy violation, not a legitimate DHCP change.
    if not D.get('LanBinding'):return True
    saved=pol['read_snapshot'](LAN,private=False,limit=512)
    if not isinstance(saved,dict) or saved.get('mac')!=LOCAL or not isinstance(saved.get('peer'),str):return False
    old=saved['peer']
    if not lan_readback(old):return False
    if refresh:
        peer=lan_peer()
        if peer!=old:
            # Replace, never append. No PF states survive an address change.
            cmd(PF,'-a',ANCHOR,'-t',TABLE,'-T','replace','-f','-',stdin=peer+'\n' if peer else '')
            if not lan_readback(peer):return False
        if peer!=old or abs(time.time()-saved.get('time',0))>=3:lan_store(peer)
    return True
def token_valid():
    if not trusted(TOKEN,private=True):return False
    t=TOKEN.read_text().strip()
    return t.isdecimal() and any(len(f)>=3 and f[0].isdigit() and f[2]==t for f in (r.split() for r in cmd(PF,'-s','References').splitlines()))
def verified_pf(tun,rules):
    with rules_lock():
        if not pol['canonical'](D,tun,rules) or current()!=rules or not trusted(TOKEN,private=True) or not lan_verify(True):return False
    return pol['layout'](cmd(PF,'-sr'),cmd(PF,'-a','*','-sr'),cmd(PF,'-a','*','-sn'),rules,cmd(PF,'-si'),cmd(PF,'-s','References'),TOKEN.read_text().strip())
def current():
    return cmd(PF,'-a',ANCHOR,'-sr')
def pfon():
    return 'Status: Enabled' in cmd(PF,'-si')
def loadpf(tun=''):
    lease=tun=='dhcp'
    if lease and (not acquiring() or not guard_alive()):raise RuntimeError('no active renewal')
    peer='' if lease else lan_peer()
    rules=('' if lease else pol['lan_definition'](D,peer))+pftext(tun)
    cmd(PF,'-n','-a',ANCHOR,'-f','-',stdin=rules)
    if 'anchor "com.apple/*" all' not in cmd(PF,'-sr'):raise RuntimeError('anchor missing')
    cmd(PF,'-a',ANCHOR,'-f','-',stdin=rules)
    if not token_valid() or not pfon():
        p=sp.run([PF,'-E'],capture_output=True,text=True,check=True)
        token=re.search(r'Token\s*:\s*(\d+)',p.stderr+p.stdout)
        if not token:raise ValueError('missing token')
        put(TOKEN,token[1])
    result=current()
    put(ACTIVE,json.dumps([tun,result]))
    if not pfon() or not pol['canonical'](D,tun,result):raise RuntimeError('PF readback')
    if D.get('LanBinding') and not lease:
        if not lan_readback(peer):raise RuntimeError('Windows address readback')
        lan_store(peer)
    else:LAN.unlink(missing_ok=True)
    return result
def locked(message='等待单机网关核验，整机外网关闭'):
    x=read(RECEIPT)
    if fresh(x,75):message=x['reason']
    put(STATUS,json.dumps({'open':False,'stage':message,'time':int(time.time())},ensure_ascii=False),0o644)
def invalidate(reason,code):
    # Keep one bounded local record across reconnects. No addresses, credentials or payloads.
    ticket=secrets.token_hex(16)
    now=stamp()
    r=dict(reason=reason,code=code,stamp=now)
    put(RECEIPT,json.dumps(r))
    put(FENCE,ticket)
    locked(reason)
    loadpf()
    try:
        last=read(PULSE).get('stamp',[])
        if len(last)==2:
            r.update(wallAge=round(now[0]-last[0],3),monotonicAge=round(now[1]-last[1],3))
        put(LAST_DENIAL,json.dumps(r,ensure_ascii=False))
    except Exception:pass
def guard_cut():
    d=read(RECEIPT)
    return dict(cut='guard',guardCode=d.get('code','') if fresh(d,90) else '')
def pulse(token):
    put(PULSE,json.dumps(dict(token=token,stamp=stamp())))
def watch():
    single=lock('watch')
    locator=Locator()
    # Independent fail-closed monitor. It may install the closed rules only.
    while not paused():
        listen=False
        try:
            mutex=lock('rules')
        except BlockingIOError:
            time.sleep(.15);continue
        try:
            try:bridge_lock=lock('bridge')
            except BlockingIOError:bridge_lock=None
            try:
                live=read(PULSE)
                running=(not bridge_lock and live.get('token')==epoch() and fresh(live,7.5))
                prev=read(ACTIVE)
                if not prev or not isinstance(prev,list) or len(prev)!=2:invalidate('本机防火墙状态丢失','state')
                elif prev[0]=='dhcp' and not acquiring():
                    invalidate('临时取址已结束，恢复关闭规则','lease')
                elif prev[0] and prev[0]!='dhcp' and not running:
                    if bridge_lock:invalidate('转发进程已结束，已恢复关闭规则','bridge')
                    elif not live.get('stamp'):invalidate('转发心跳文件无法读取，已恢复关闭规则','missing')
                    elif live.get('token')!=epoch():invalidate('转发会话已变更，已恢复关闭规则','epoch')
                    else:invalidate('本机转发进程心跳过期，已恢复关闭规则','expired')
                elif current()!=prev[1] or not pol['canonical'](D,prev[0],prev[1]):invalidate('防火墙规则变化，已恢复关闭规则','rules')
                elif not pfon():invalidate('防火墙曾被关闭，已恢复关闭规则','disabled')
                elif not token_valid():invalidate('防火墙引用已丢失，已恢复关闭规则','reference')
                elif prev[0]!='dhcp' and not lan_verify(True):invalidate('Windows 管理地址表异常，已重置并重新核验','lan')
                elif prev[0] and paused():invalidate('Mac 已主动暂停','pause')
                elif not running and read(STATUS).get('open'):locked()
                elif running and prev[0] and prev[0]!='dhcp':listen=True
                put(HEALTH,json.dumps(dict(stamp=stamp(),pid=os.getpid())))
            finally:
                if bridge_lock:bridge_lock.close()
        except Exception as e:
            listen=False
            print(type(e).__name__,file=sys.stderr,flush=True)
            try:invalidate('本机独立守护无法核验规则','error')
            except Exception:pass
        finally:mutex.close()
        locator.poll(listen)
        time.sleep(.75)
    locator.close()
def stop(signum,frame):
    raise InterruptedError()
def writeall(data):
    v=memoryview(data)
    while v:
        n=os.write(1,v)
        if n<=0: raise EOFError()
        v=v[n:]
def frame(raw):
    writeall(struct.pack('!H',len(raw))+raw)
def report(obj):
    frame(b'!'+json.dumps(obj,ensure_ascii=False,separators=(',',':')).encode())
def timezone_pinned(path=Path('/var/db/timed/Library/Preferences/com.apple.timed.plist')):
    # On this version of macOS timed can follow Location even if the older
    # com.apple.timezone.auto Active preference is false. Never assume a
    # missing key, an integer zero or unreadable settings are evidence.
    try:
        with path.open('rb') as f:
            return plistlib.load(f).get('TMAutomaticTimeZoneEnabled') is False
    except Exception:
        return False
FILES=['Identity', 'Inventory', 'KeyBox', 'NodeBox', 'WebProbe', 'browser.js', 'cleanup.py', 'guard.py', 'guest.py', 'local.minigate.solo.plist', 'location', 'network.py', 'policy.py', 'release.py', 'runtime/psutil/__init__.py', 'runtime/psutil/_common.py', 'runtime/psutil/_ntuples.py', 'runtime/psutil/_psosx.py', 'runtime/psutil/_psposix.py', 'runtime/psutil/_psutil_osx.abi3.so', 'solo.py', 'Relay', 'enabled', 'machine.json', 'manifest.json']
def trusted_bundle():
    p=Path('/Library/LaunchDaemons/local.minigate.solo.plist')
    return all(trusted(ROOT/x) for x in FILES) and trusted(p) and p.read_bytes()==(ROOT/p.name).read_bytes() and trusted(ROOT,folder=True) and trusted(ROOT/'Private',private=True,folder=True) and trusted(ROOT/'Private/probe',private=True) and not Path('/Library/MiniGate/enabled').exists()
def wake():
    return cmd('sysctl','-n','kern.waketime',ok=False).strip()
def fileset():
    return pol['digest']([(s.st_ino,s.st_mtime_ns,s.st_ctime_ns,s.st_size) for s in [(ROOT/f).lstat() for f in FILES]])
def verify_lan_block():
    # Test the declared LAN block in the service context as well. The desktop
    # context may be denied before the packet reaches PF. Both must be denied.
    def hits():
        return pol['pfhits'](cmd(PF,'-a',ANCHOR,'-s','labels'))['mg_lan']
    before=hits()
    with socket.socket(socket.AF_INET,socket.SOCK_STREAM) as probe:
        probe.settimeout(.28)
        probe.bind((LOCAL,0))
        if probe.connect_ex((PEER,445))==0:return False
    return hits()>before
def audit(tun,rules,challenge=False):
    pf=verified_pf(tun,rules)
    if challenge and pf:pf=verify_lan_block()
    loc=cmd('networksetup','-getcurrentlocation').strip()
    ipv4=cmd('netstat','-rn','-f','inet')
    ipv6=cmd('netstat','-rn','-f','inet6')
    physical=cmd('networksetup','-getinfo','MiniGateSolo Wi-Fi')
    onlyLAN=all(x in physical.splitlines() for x in ('Router: (null)','IP address: '+LOCAL,'IPv6: Off','Subnet mask: '+D['Mask']))
    route4=pol['route_table'](ipv4,tun,D)
    probes=[cmd('route','-n','get',ip,ok=False) for ip in ('1.1.1.1','223.5.5.5')]
    ep=cmd('route','-n','get',D['Endpoint'],ok=False)
    route=onlyLAN and route4 and all('interface: '+tun in t for t in probes) and ('interface: '+NIC) in ep and ('gateway: '+D['Gateway']) in ep
    nics,v6=pol['interfaces'](cmd('ifconfig','-a'),tun,D)
    v6=v6 and not any(row.startswith('default') and not re.fullmatch(r'default\s+fe80::%utun\d+\s+\S*I\S*\s+utun\d+\s*',row) for row in ipv6.splitlines())
    v6=v6 and 'interface:' not in cmd('route','-n','get','-inet6','2606:4700:4700::1111',ok=False)
    forwarding=all(cmd('sysctl','-n',k).strip()=='0' for k in ('net.inet.ip.forwarding','net.inet6.ip6.forwarding'))
    dns=cmd('scutil','--dns')
    names=re.findall(r'nameserver\[\d+\]\s*:\s*(\S+)',dns)
    custom=Path('/etc/resolver')
    safe_dns=bool(names) and set(names)=={DNS} and not (custom.exists() and any(custom.iterdir()))
    hosts=Path('/etc/hosts').read_text().splitlines()
    for l in hosts:
        fields=l.partition('#')[0].split()
        if fields and (len(fields)<2 or fields[0] not in ('127.0.0.1','::1','255.255.255.255') or set(fields[1:])-{'localhost','broadcasthost'}):safe_dns=False
    proxy=cmd('scutil','--proxy')
    clean=not re.search(r'(?:HTTP|HTTPS|SOCKS|ProxyAutoConfig|ProxyAutoDiscovery|FTP|Gopher|RTSP)Enable\s*:\s*1',proxy)
    system=timezone_pinned() and os.path.realpath('/etc/localtime').endswith('/'+D['Zone'])
    hits=pol['pfhits'](cmd(PF,'-a',ANCHOR,'-s','labels'))
    alive=pol['guard_health'](HEALTH)
    active=sp.run(['/usr/bin/pgrep','-u',str(D['UID']),'-x','Claude|claude'],stdout=sp.DEVNULL,stderr=sp.DEVNULL,timeout=2).returncode!=1
    identity=pol['digest']([D,fileset(),tun,socket.if_nametoindex(tun),socket.if_nametoindex(NIC),loc,rules,wake(),alive.get('pid')])
    return dict(pf=pf,route=route,location=loc=='MiniGateSolo',forwarding=forwarding,dns=safe_dns,proxy=clean,ipv6=v6,system=system,tun=tun,paused=paused(),
        pair=D['ID'],active=active,watch=fresh(alive,4.5),nics=nics,integrity=trusted_bundle(),path=identity,utc=int(time.time()*1000),
        offset=-int(time.localtime().tm_gmtoff/60),lanHits=hits['mg_lan'],localHits=hits['mg_local'])
def configure(tun):
    cmd('ifconfig',tun,'inet',SOURCE,DNS,'netmask','255.255.255.252','mtu','1420','up')
    cmd('route','-n','add','-net','0.0.0.0/1','-interface',tun)
    cmd('route','-n','add','-net','128.0.0.0/1','-interface',tun)
    # Attach an ephemeral DNS/IP service so reachability follows the tunnel.
    data='''open
d.init
d.add Addresses * 198.19.77.2
d.add SubnetMasks * 255.255.255.252
d.add InterfaceName TUN
d.add Router 198.19.77.1
d.add OverridePrimary # 1
set State:/Network/Service/DA1C689A-A455-465E-9310-A4AA92356CA9/IPv4
d.init
d.add ServerAddresses * 198.19.77.1
d.add SupplementalMatchDomains * ""
set State:/Network/Service/DA1C689A-A455-465E-9310-A4AA92356CA9/DNS
quit
'''
    cmd('scutil',stdin=data.replace('TUN',tun))
def cleanup():
    cmd('scutil',stdin='open\nremove State:/Network/Service/DA1C689A-A455-465E-9310-A4AA92356CA9/DNS\nremove State:/Network/Service/DA1C689A-A455-465E-9310-A4AA92356CA9/IPv4\nquit\n',ok=False)
def bridge():
    singleton=lock('bridge')
    locked()
    seq=revision()
    if paused():report(dict(paused=True));return
    if not (ROOT/'enabled').is_file() or cmd('networksetup','-getcurrentlocation').strip()!='MiniGateSolo':report(dict(cut='inactive'));return
    if not trusted_bundle() or not guard_alive():raise RuntimeError('guard not ready')
    with rules_lock():
        loadpf()
        ticket=epoch()
        pulse(ticket)
    tunSock=socket.socket(socket.AF_SYSTEM,socket.SOCK_DGRAM,socket.SYSPROTO_CONTROL)
    tunSock.connect('com.apple.net.utun_control')
    tun=tunSock.getsockopt(socket.SYSPROTO_CONTROL,2,64).rstrip(b'\x00').decode('ascii')
    if not re.fullmatch('utun[0-9]+',tun):raise ValueError('tun name')
    af=struct.pack('!I',socket.AF_INET)
    signal.signal(signal.SIGTERM,stop)
    signal.signal(signal.SIGHUP,stop)
    try:
        with rules_lock():
            if ticket!=epoch():raise RuntimeError('stale')
            pulse(ticket)
            rules=loadpf(tun)
        configure(tun)
        events=socket.socket(socket.AF_ROUTE,socket.SOCK_RAW,0)
        events.setblocking(False)
        report(dict(ready=True,tun=tun))
        force=''
        changed=False
        count=0
        baseline=''
        first=stamp()
        first_uptime=time.monotonic()
        first_wake=wake()
        last_wall=time.time()
        lastMono=time.clock_gettime(time.CLOCK_MONOTONIC)
        last=time.monotonic()
        serial=0
        pending=b''
        control=b''
        lastAudit=0
        while True:
            now=time.monotonic()
            if epoch()!=ticket:report(guard_cut());break
            if paused():report(dict(paused=True));break
            if seq!=revision():report(dict(cut='recheck'));break
            # CLOCK_MONOTONIC on this Mac includes time asleep. Python's
            # monotonic() uses mach_absolute_time, which stops during sleep.
            # Keep the same deadlines, but diagnose the cause separately.
            elapsed_sleep=(time.clock_gettime(time.CLOCK_MONOTONIC)-first[1])-(now-first_uptime)
            if elapsed_sleep>1:report(dict(cut='wake'));break
            health=pol['guard_health'](HEALTH)
            if not health:report(dict(cut='heartbeat',guardCode='watch-read'));break
            if not fresh(health,4.5):report(dict(cut='heartbeat',guardCode='watch'));break
            if now-last>7.5:report(dict(cut='heartbeat',guardCode='relay'));break
            if time.time()-last_wall>7.5 or time.time()<last_wall-1 or time.clock_gettime(time.CLOCK_MONOTONIC)-lastMono>7.5:
                report(dict(cut='heartbeat',guardCode='clock'));break
            if force or now-lastAudit>4 or (changed and now-lastAudit>.4):
                lastAudit=now
                serial+=1
                result=audit(tun,rules,bool(force))
                if not baseline:baseline=result['path']
                result.update(serial=serial,proof=force,events=count,listener=True)
                force=''
                changed=False
                if first_wake!=wake():report(dict(cut='wake'));break
                if result['path']!=baseline or not pol['continuous'](*first,24*3600+30):
                    report(dict(cut='changed'));break
                if epoch()!=ticket:report(guard_cut());break
                report(result)
                if not all(result[k] for k in ('pf','route','location','forwarding','dns','proxy','ipv6','system','watch','integrity','nics','listener')):break
            # Only Relay may publish a positive status with its own timestamp.
            # Never make an old heartbeat appear current if Relay stops.
            rd,_,_=select.select([tunSock,0,events,3],[],[],0.20)
            if 3 in rd:
                buf=os.read(3,65536)
                if not buf:break
                control,messages=pol['controls'](control,buf)
                for info in messages:
                    if info.get('stop'):return
                    request=info.get('request')
                    if isinstance(request,str) and re.fullmatch('[0-9a-f]{32}',request):
                        force=request
                    elif info.get('beat') is True:
                        if not pol['valid_heartbeat'](info,time.time()) or epoch()!=ticket:
                            report(dict(cut='heartbeat',guardCode='packet'));return
                        last_wall=time.time()
                        lastMono=time.clock_gettime(time.CLOCK_MONOTONIC)
                        pulse(ticket)
                        last=time.monotonic()
                        if info.get('open') and RECEIPT.exists():RECEIPT.unlink(missing_ok=True)
                    else:raise ValueError('unknown control message')
            if events in rd:
                for _ in range(128):
                    try:notice=events.recv(65536)
                    except BlockingIOError:break
                    if not notice:raise EOFError()
                    if pol['relevant'](notice):
                        count+=1
                        changed=True
            if tunSock in rd:
                packet=tunSock.recv(65536)
                if packet[:4]==af and 24<=len(packet)<=1424:frame(packet[4:])
            if 0 in rd:
                chunk=os.read(0,65536)
                if not chunk:break
                pending+=chunk
                while len(pending)>=2:
                    n=struct.unpack('!H',pending[:2])[0]
                    if n>16384 or n==0:raise ValueError('invalid size')
                    if len(pending)<n+2:break
                    payload,pending=pending[2:n+2],pending[n+2:]
                    if len(payload)<=1420 and len(payload)>=20 and payload[0]>>4==4 and payload[16:20]==socket.inet_aton(SOURCE):
                        tunSock.send(af+payload)
    except InterruptedError:
        pass
    except Exception as e:
        try:report(dict(cut='local'))
        except Exception:pass
        raise
    finally:
        locked()
        tunSock.close()
        try:
            with rules_lock():
                PULSE.unlink(missing_ok=True)
                loadpf()
        finally:cleanup()
if __name__=='__main__':
    mode=sys.argv[1] if len(sys.argv)==2 else ''
    if mode=='watch':watch()
    elif mode=='bridge':bridge()
    elif mode=='lock':
        with rules_lock():loadpf();locked()
    elif mode=='isolate':
        # Revoke the previous bridge generation before waiting for a hung child.
        # A late heartbeat must never reactivate the previous PF rules.
        with rules_lock():
            put(FENCE,secrets.token_hex(16))
            locked('转发已中断，正在核验网络保护')
            loadpf()
    elif mode=='lease':
        with rules_lock():
            active=read(ACTIVE)
            if (not acquiring() or not active or active[0]!='' or current()!=active[1]
                or not pol['canonical'](D,'',active[1]) or not lan_readback('') or not token_valid() or not pfon()
                or cmd('networksetup','-getcurrentlocation').strip()!='MiniGateSolo'):raise RuntimeError('not in locked state')
            loadpf('dhcp')
    elif mode=='check':
        cmd(PF,'-n','-a',ANCHOR,'-f','-',stdin=pol['lan_definition'](D,'')+pftext('utun9'))
        if D.get('LanBinding') and D.get('WiFiDHCP') is True:cmd(PF,'-n','-a',ANCHOR,'-f','-',stdin=pftext('dhcp'))
        print('syntax ok')
    elif mode=='audit':print(json.dumps(audit(*json.loads(ACTIVE.read_text()))))
    elif mode=='pause':put(PAUSE,'manual');locked()
    elif mode=='resume':PAUSE.unlink(missing_ok=True)
    elif mode=='shutdown':cleanup()
    else:sys.exit(64)

def release(final_check):
    # Only an authenticated in-process transition can reach this routine.
    singleton=lock('bridge')
    if not ACTIVE.exists() or current()!=json.loads(ACTIVE.read_text())[1]:raise RuntimeError('unexpected rules')
    final_check()
    cmd(PF,'-a',ANCHOR,'-F','rules')
    if token_valid():cmd(PF,'-X',TOKEN.read_text())
    TOKEN.unlink(missing_ok=True)
    LAN.unlink(missing_ok=True)
    ACTIVE.unlink()
    cleanup()
    locked()
