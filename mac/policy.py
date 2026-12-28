"""Side-effect-free checks shared by the privileged bridge and the local installer."""
import ipaddress, os, re, stat, struct, time, json, hashlib, hmac
from pathlib import Path

VERSION='2.1.0'
SOURCE='198.19.77.2'
DNS='198.19.77.1'
ANCHOR='com.apple/000.MiniGateSolo'
LOCAL_PORTS=(53,853,7890,9090,9097,19090)
LAN_TABLE='mgs_win37'
LAN_PORTS=(22,5900)
DISCOVERY_CLIENT=42108
DISCOVERY_SERVER=42109
PRIVATE_LAN=('10.0.0.0/8','172.16.0.0/12','192.168.0.0/16')
def hardware(value):
    """Normalize the variable width hex octets printed by macOS arp."""
    if not isinstance(value,str) or not re.fullmatch(r'(?:[0-9a-fA-F]{1,2}:){5}[0-9a-fA-F]{1,2}',value):return ''
    b=bytes(int(x,16) for x in value.split(':'))
    if b[0]&1 or not any(b):return ''
    return b.hex(':')
def binding_mac(d,record):
    # The public configuration contains only a commitment to the private pin.
    if not isinstance(record,dict) or set(record)!={'adapter','pair','salt'}:return ''
    if record['pair']!=d['ID'] or not re.fullmatch(r'[0-9a-f]{32}',str(record['salt'])):return ''
    if digest(record)!=d.get('LanBinding'):return ''
    return hardware(record['adapter'])
def eligible(d,addr):
    try:
        ip=ipaddress.IPv4Address(addr)
        net=ipaddress.IPv4Network(d['Mac']+'/'+d['Mask'],strict=False)
        return (str(ip)==addr and ip in net and ip not in (net.network_address,net.broadcast_address)
                and addr not in (d['Mac'],d['Gateway'])
                and any(net.subnet_of(ipaddress.IPv4Network(n)) for n in PRIVATE_LAN))
    except (TypeError,ValueError,KeyError):return False
def neighbor(d,adapter,raw):
    """Admit one live neighbor on the selected link. Never infer a /24 or scan it."""
    if not adapter or hardware(adapter)!=adapter or len(raw)>1048576:return ''
    candidates=set()
    seen={}
    def live(age):
        return re.fullmatch(r'(?:[0-9]+[dhms])+',age) and any(x in '123456789' for x in age)
    for line in raw.splitlines():
        row=line.split()
        if len(row)<5 or row[4]!=d['Nic']:continue
        ip,link,outgoing,incoming=row[:4]
        mac=hardware(link)
        if not mac:continue
        if mac==adapter and ip in (d['Mac'],d['Gateway']):return ''
        if not eligible(d,ip):continue
        seen.setdefault(ip,set()).add(mac)
        if mac==adapter and live(outgoing) and live(incoming):candidates.add(ip)
    if len(candidates)!=1:return ''
    ip=candidates.pop()
    return ip if seen[ip]=={adapter} else ''
def gateway_unresolved(m,raw):
    """Consider an ARP cache miss only when the numeric table was readable."""
    if not isinstance(raw,str) or len(raw)>1048576:return False
    lines=raw.strip().splitlines()
    if not lines:return False
    header=lines[0].split()
    if header[:3]==['Neighbor','Linklayer','Address']:header.pop(1)
    if header[:5]!=['Neighbor','Address','Expire(O)','Expire(I)','Netif']:return False
    rows=[]
    for line in lines[1:]:
        row=line.split()
        if not row:continue
        if len(row)<5:return False
        try:ipaddress.IPv4Address(row[0])
        except ValueError:return False
        if row[0]==m['Gateway'] and row[4]==m['Nic']:rows.append(row)
    if not rows:return True
    if len(rows)!=1:return False
    _,link,outgoing,incoming=rows[0][:4]
    return link=='(incomplete)' or (bool(hardware(link)) and outgoing==incoming=='expired')

class AutoLease:
    """A hint to request protected DHCP, never a network grant. Monotonic seconds."""
    def __init__(self):
        self.after=0
        self.reset()
    def reset(self):
        self.key=None
        self.last=0
        self.pending=False
    def renewed(self,now):
        self.reset()
        self.after=now+60
    def observe(self,key,reason,missing,now):
        suspect=reason in ('address','route','unreachable') or (reason=='tcp_timeout' and missing is True)
        if not key or not suspect or now<self.after:
            self.reset()
            return False
        self.pending=self.key==key and self.last<=now<=self.last+45
        self.key,self.last=key,now
        return self.pending
    def consume(self,key,now):
        if not self.pending:return False
        if not key or self.key!=key or not self.last<=now<=self.last+15:
            self.reset()
            return False
        self.renewed(now)
        return True

def lan_definition(d,ip):
    if not d.get('LanBinding'):
        if ip:raise ValueError('missing pairing')
        return ''
    if ip and not eligible(d,ip):raise ValueError('nonlocal management peer')
    return 'table <'+LAN_TABLE+'> { '+ip+' }\n'
def lan_table_ok(d,ip,raw):
    return (not ip or eligible(d,ip)) and raw.split()==([ip] if ip else [])
def discovery_key(d,pin,record):
    # This separate secret is invalidated by re-pairing the Wi-Fi adapter.
    if not binding_mac(d,pin) or not isinstance(record,dict):return b''
    if set(record)!={'binding','key'} or record['binding']!=d.get('LanBinding'):return b''
    k=record['key']
    if not isinstance(k,str) or not re.fullmatch('[0-9a-f]{64}',k) or not int(k,16):return b''
    return bytes.fromhex(k)
def discovery_reply(d,key,source,port,query,now,seen):
    """Fixed-size challenge. No DNS, command, address, key or name in the payload."""
    if not d.get('LanBinding') or len(key)!=32 or port!=DISCOVERY_CLIENT or len(query)!=64:return b''
    if not eligible(d,source):return b''
    issued=struct.unpack('!Q',query[:8])[0]
    if abs(issued-now)>90:return b''
    network=ipaddress.IPv4Network(d['Mac']+'/'+d['Mask'],strict=False)
    pc=ipaddress.IPv4Address(source).packed
    header=query[:32]
    expected=hmac.digest(key,b'VNC++/1/ask\0'+header+pc+network.broadcast_address.packed,'sha256')
    if not hmac.compare_digest(expected,query[32:]) or header in seen:return b''
    for h,until in list(seen.items()):
        if until<now:del seen[h]
    if len(seen)>=256:return b''
    seen[header]=issued+90
    return header+hmac.digest(key,b'VNC++/1/reply\0'+header+pc+ipaddress.IPv4Address(d['Mac']).packed,'sha256')
def lan_snapshot(m,ip,mask,gateway):
    # The original peer never serves as a fallback for a device binding.
    net=ipaddress.ip_network(ip+'/'+mask,strict=False)
    peer=ipaddress.ip_address(m['ManagementPeer'])
    legacy=not m.get('LanBinding') and peer in net and str(peer) not in (ip,gateway) and m.get('TrustedLAN')==str(net)
    return verify_machine(dict(m,Mac=ip,Mask=mask,Gateway=gateway,Management=legacy,PC=str(peer) if legacy else gateway))
def dhcp_snapshot(m,packet,actual):
    """Only consume the IPv4 tuple. Ignore DHCP DNS, search domains and other routes."""
    def one(pattern):
        values=re.findall(pattern,packet,re.M)
        if len(values)!=1:raise ValueError('missing or ambiguous DHCP field')
        return values[0]
    if len(packet)>32768 or not re.search(r'(?m)^dhcp_message_type \(uint8\): ACK 0x5\s*$',packet):
        raise ValueError('not a DHCP ACK')
    ip=one(r'^yiaddr = ([0-9.]+)[ \t]*$')
    mask=one(r'^subnet_mask \(ip\): ([0-9.]+)[ \t]*$')
    gateway=one(r'^router \(ip_mult\): \{([0-9.]+)\}[ \t]*$')
    if ip!=actual:raise ValueError('lease changed')
    return lan_snapshot(m,ip,mask,gateway)
def verify_machine(d):
    if d.get('Version')!=VERSION or not re.fullmatch(r'[0-9a-f]{32}',d.get('ID','')):raise ValueError('pairing version')
    if not re.fullmatch(r'en\d{1,3}',d['Nic']) or not re.fullmatch(r'[A-Za-z0-9_][A-Za-z0-9_.-]{0,62}',d['User']):raise ValueError('network adapter/user')
    if type(d['UID']) is not int or d['UID']<501:raise ValueError('session')
    if not re.fullmatch(r'SHA256:[A-Za-z0-9+/]{43}',d['Key']):raise ValueError('host key')
    if any(not isinstance(d.get(k),str) or not d[k] or len(d[k])>125 or any(ord(c)<32 for c in d[k]) for k in ('Original','Zone')):raise ValueError('settings')
    if d['Original'] in ('MiniGate','MiniGateSolo') or d['Original'].startswith('-'):raise ValueError('original network')
    if d['Zone']=='Local' or not re.fullmatch(r'[A-Za-z0-9_+-]+(?:/[A-Za-z0-9_+-]+)*',d['Zone']):raise ValueError('zone')
    slot=d.get('CredentialSlot','')
    if d.get('DeviceAuth','') not in ('','mgsolo-v1') or (d.get('DeviceAuth') and not slot):raise ValueError('device key mode')
    if not isinstance(slot,str) or (slot and not re.fullmatch(r'[0-9a-f]{32}',slot)):raise ValueError('credential slot')
    a=ipaddress.IPv4Address(d['Mac']);b=ipaddress.IPv4Address(d['PC'])
    s=ipaddress.IPv4Network(d['Mac']+'/'+d['Mask'],strict=False)
    if str(s.netmask)!=d['Mask'] or not 8<=s.prefixlen<=30 or a==b or b not in s or any(v in (s.network_address,s.broadcast_address) for v in [a,b]):raise ValueError('subnet')
    if not any(s.subnet_of(ipaddress.ip_network(n)) for n in ('192.168.0.0/16','172.16.0.0/12','10.0.0.0/8')):raise ValueError('private LAN required')
    srv=ipaddress.IPv4Address(d['Endpoint'])
    gateway=ipaddress.IPv4Address(d['Gateway'])
    if not srv.is_global or srv.is_multicast or str(srv)!=d['Endpoint'] or gateway not in s or gateway in (a,s.network_address,s.broadcast_address):raise ValueError('invalid upstream')
    if type(d.get('Management')) is not bool:raise ValueError('management mode')
    if 'LanBinding' in d and (not isinstance(d['LanBinding'],str) or not re.fullmatch('[0-9a-f]{64}',d['LanBinding']) or d['Management'] or d['PC']!=d['Gateway']):
        raise ValueError('inconsistent Windows binding')
    return d
def trusted(path,private=False,uid=0,folder=False):
    try:
        s=path.lstat()
        return s.st_uid==uid and (stat.S_ISDIR(s.st_mode) if folder else stat.S_ISREG(s.st_mode) and s.st_nlink==1) and not s.st_mode & (0o077 if private else 0o022)
    except OSError:return False
def rules(d,tun=''):
    if tun and tun!='dhcp' and not re.fullmatch(r'utun[0-9]{1,4}',tun):raise ValueError('tunnel')
    n=d['Nic'];m=d['Mac'];p=d['PC']
    v=['block return out quick on lo0 proto { tcp udp } to any port { '+', '.join(map(str,LOCAL_PORTS))+' } label "mg_local"',
       'pass quick on lo0 all no state']
    if tun=='dhcp':
        # Exclusive address acquisition. No tunnel, management peer, DNS,
        # ordinary LAN access or server connection can coexist with this mode.
        verify_machine(d)
        if not d.get('LanBinding') or d.get('WiFiDHCP') is not True:raise ValueError('not a paired DHCP network')
        for source in PRIVATE_LAN:
            for target in ('255.255.255.255',source):
                v.append(f'pass in quick on {n} inet proto udp from {source} port 67 to {target} port 68 user = 0 no state')
        v.append(f'pass out quick on {n} inet proto udp from 0.0.0.0 port 68 to 255.255.255.255 port 67 user = 0 no state')
        return '\n'.join(v+['block drop quick all',''])
    v.extend([f"pass out quick on {n} inet proto tcp from {m} to {d['Endpoint']} port 22 user = 0 flags any no state",
              f"pass in quick on {n} inet proto tcp from {d['Endpoint']} port 22 to {m} flags A/A no state"])
    if d.get('LanBinding'):
        verify_machine(d)
        for port in LAN_PORTS:
            v.extend([f'pass in quick on {n} inet proto tcp from <{LAN_TABLE}> port 1024:65535 to {m} port {port} flags any no state',
                      f'pass out quick on {n} inet proto tcp from {m} port {port} to <{LAN_TABLE}> port 1024:65535 flags A/A no state'])
        # Enabled in memory by guard.py only for a locally enrolled pair.
        # A closed guard or an exclusive DHCP refresh has no discovery rules.
        if tun and d.get('_vnc_discovery') is True:
            net=ipaddress.IPv4Network(m+'/'+d['Mask'],strict=False)
            v.extend([f'pass in quick on {n} inet proto udp from {net} port {DISCOVERY_CLIENT} to {net.broadcast_address} port {DISCOVERY_SERVER} user = 0 no state',
                      f'pass out quick on {n} inet proto udp from {m} port {DISCOVERY_SERVER} to {net} port {DISCOVERY_CLIENT} user = 0 no state'])
    elif d['Management']:
        v.extend([f'pass in quick on {n} inet proto tcp from {p} to {m} port 22 flags any no state',
                  f'pass out quick on {n} inet proto tcp from {m} port 22 to {p} flags A/A no state'])
    v.append(f'block drop out quick on {n} inet proto tcp from {m} to {p} port 445 label "mg_lan"')
    if tun:v.extend([f'pass out quick on {tun} inet from {SOURCE} to any no state',f'pass in quick on {tun} inet from any to {SOURCE} no state'])
    return '\n'.join(v+['block drop quick all',''])
def canonical(d,tun,raw):
    # PF may reorder disjoint interfaces. Local denies must precede the loopback permit.
    expected=[f'block return out quick on lo0 proto {proto} from any to any port = {p} label "mg_local"' for proto in ('tcp','udp') for p in LOCAL_PORTS]
    expected.extend(re.sub(r' port (22|445|5900|67|68|42108|42109)\b',r' port = \1',l.replace(' flags any no state',' no state')) for l in rules(d,tun).splitlines()[1:])
    got=[l.strip() for l in raw.strip().splitlines()]
    if not got or sorted(got)!=sorted(expected) or got[-1]!='block drop quick all':return False
    pos=got.index('pass quick on lo0 all no state')
    return all(i<pos for i,l in enumerate(got) if 'mg_local' in l)
def layout(root,tree,nat,own,status,refs,token):
    ref=[r.split() for r in refs.splitlines()]
    if not token.isdecimal() or not any(len(row)>=3 and row[0].isdecimal() and row[2]==token for row in ref):return False
    if not re.search(r'(?m)^Status: Enabled\b',status) or not re.search(r'(?m)^\s*current entries\s+0\s*$',status):return False
    lines=lambda t:[v.strip() for v in t.splitlines() if v.strip()]
    if lines(root)!=['scrub-anchor "com.apple/*" all fragment reassemble','anchor "com.apple/*" all']:return False
    if lines(nat)!=['nat-anchor "com.apple/*" all','rdr-anchor "com.apple/*" all']:return False
    depth=0; start=None; seen=False; actual=[]
    for row in lines(tree):
        if row=='anchor "000.MiniGateSolo" all {':
            if seen or depth!=1:return False
            seen=True;start=depth+1
        if row.endswith('{'):
            if not row.startswith('anchor "') or (start and depth>=start):return False
            depth+=1
        elif row=='}':
            if start==depth:start=None
            depth-=1
            if depth<0:return False
        elif start:actual.append(row)
        elif not row.startswith(('scrub-anchor ','block ')):return False
    return seen and depth==0 and actual==lines(own)
def pfhits(labels):
    values={'mg_local':0,'mg_lan':0}
    for l in labels.splitlines():
        a=l.split()
        if len(a)>=4 and a[0] in values and a[2].isdigit():values[a[0]]+=int(a[2])
    return values
def interfaces(s,tun,d):
    dev=None; pairs=[];v6=True; flags=set()
    for row in s.splitlines():
        if row and not row[0].isspace():
            dev=row.split(':',1)[0]
            if 'UP' in row.split('<')[-1].split('>')[0].split(','):flags.add(dev)
        f=row.split()
        if len(f)>1 and f[0]=='inet':pairs.append((dev,f[1]))
        if len(f)>1 and f[0]=='inet6':
            x=ipaddress.IPv6Address(f[1].split('%')[0])
            if not x.is_loopback and not x.is_link_local and not x.is_multicast:v6=False
    desired={('lo0','127.0.0.1'),(d['Nic'],d['Mac']),(tun,SOURCE)}
    return set(pairs)==desired and len(pairs)==len(desired) and {tun,d['Nic'],'lo0'}<=flags,v6
def route_table(raw,tun,d):
    required={'0/1','128.0/1','default'}
    endpoint=False
    home=ipaddress.ip_network(d['Mac']+'/'+d['Mask'],strict=False)
    for row in raw.splitlines():
        x=row.split()
        if len(x)<4 or x[0]=='Destination':continue
        dest,via,flags,nic=x[:4]
        if dest in required:
            if nic!=tun:return False
            required.remove(dest)
        if dest.split('/')[0]==d['Endpoint']:
            if endpoint or nic!=d['Nic'] or via!=d['Gateway'] or 'G' not in flags or 'H' not in flags or dest not in (d['Endpoint'],d['Endpoint']+'/32'):return False
            endpoint=True
            continue
        if nic==tun:continue
        if not dest[0].isdigit():return False
        name=dest.split('/')[0]
        ip=ipaddress.ip_address(name+'.0'*(3-name.count('.')))
        if nic=='lo0' and (ip.is_loopback or str(ip)==d['Mac']):continue
        if nic==d['Nic'] and (ip in home or ip.is_link_local or ip.is_multicast or str(ip)=='255.255.255.255') and 'G' not in flags:continue
        return False
    return not required and endpoint
def relevant(buf):
    if len(buf)<12:return True
    n,ver,kind=struct.unpack_from('=HBB',buf)
    if n!=len(buf) or ver!=5:return True
    if kind in (12,13,14,18,6,9,10):return True
    if kind in (1,2,3):
        f=struct.unpack_from('=I',buf,8)[0]
        return not f&0x20000 and not f&0x400
    return False
def continuous(a,b,age):
    w=time.time()-a;m=time.clock_gettime(time.CLOCK_MONOTONIC)-b
    return 0<=w<age and 0<=m<age and abs(w-m)<2
def read_snapshot(path,uid=0,private=True,limit=16384):
    # APFS can report st_nlink == 0 for an inode concurrently replaced by
    # rename(). Validate the open file instead of checking a different inode
    # by path. Only a replaced inode gets a bounded retry, without sleeping.
    for _ in range(6):
        try:
            fd=os.open(path,os.O_RDONLY|os.O_NONBLOCK|os.O_NOFOLLOW|os.O_CLOEXEC)
            try:
                st=os.fstat(fd)
                if not stat.S_ISREG(st.st_mode) or st.st_uid!=uid or st.st_mode&(0o077 if private else 0o022) or st.st_size>limit:return {}
                if st.st_nlink==0:continue
                if st.st_nlink!=1:return {}
                raw=os.read(fd,limit+1)
                after=os.fstat(fd)
                if after.st_nlink==0:continue
                if after.st_nlink!=1 or len(raw)!=st.st_size or after.st_size!=st.st_size or after.st_mtime_ns!=st.st_mtime_ns or after.st_mode!=st.st_mode or after.st_uid!=uid:return {}
            finally:os.close(fd)
            return json.loads(raw)
        except (OSError,ValueError):return {}
    return {}
def guard_health(path,uid=0):
    d=read_snapshot(path,uid,limit=512)
    if not isinstance(d,dict) or type(d.get('pid'))!=int or d['pid']<=1:return {}
    st=d.get('stamp')
    if not isinstance(st,list) or len(st)!=2 or any(type(x) not in (int,float) for x in st):return {}
    return d
def process_alive(beat,pid,now):
    if not isinstance(beat,dict) or type(beat.get('pid')) is not int or beat['pid']!=pid:return False
    return type(beat.get('utc')) in (int,float) and -1<now-beat['utc']<12
def valid_heartbeat(message,now):
    if message.get('version')!=VERSION or type(message.get('open')) is not bool or message.get('beat') is not True:return False
    stamp=message.get('time')
    if type(stamp) is not int or abs(now-stamp)>6:return False
    if message['open']:
        deadline=message.get('until')
        checks=message.get('checks')
        if type(deadline) is not int or deadline<=now or not 0<deadline-stamp<=56:return False
        if not isinstance(checks,dict) or set(checks)!=set('egress_policy proxy_transport dns_transport guest_settings browser_settings filesystem_boundary management_boundary fail_closed udp_policy ipv6_policy exit_consistency'.split()) or not all(isinstance(x,str) and x for x in checks.values()):return False
    return True
def controls(pending,chunk):
    if not chunk:raise EOFError()
    pending+=chunk
    frames=[]
    while len(pending)>=2:
        n=struct.unpack('!H',pending[:2])[0]
        if not 1<=n<=16384:raise ValueError('control length')
        if len(pending)<n+2:break
        info=json.loads(pending[2:2+n])
        if type(info)!=dict:raise ValueError('control type')
        frames.append(info)
        pending=pending[2+n:]
    return pending,frames
def digest(obj):
    return hashlib.sha256(json.dumps(obj,sort_keys=True,separators=(',',':')).encode()).hexdigest()
def retry_delay(message,consecutive):
    """Only shorten the delay after a known network interruption."""
    transient=('独立出口采样重试仍未取得响应','SSH 通道失去响应','出口 SSH 已中断','Mac 心跳超时',
               '出口 · SSH 连接在传输前中断','出口 · SSH 握手超时','出口 · TCP 建连超时','转发心跳超时','网关心跳中断','固定出口地区采样超时','系统唤醒，重新全检')
    if not isinstance(message,str) or not message.startswith(transient):return 5
    return (.4,1.2,2.4,5)[min(3,max(0,consecutive))]

def guest_retry(phase,elapsed,kind,data):
    if phase not in ('initial','periodic') or not 0<=elapsed<5:return False
    if kind=='term':
        # curl -w reports 000 only if no HTTP response code was received.
        rc,text=data
        return rc in (6,7,28,52,56) and text=='000'
    if kind=='web':
        # Only a DNS or TCP connect failure before receiving a page.
        return (set(data)=={'result','code'} and data['result']=='denied'
                and data['code'] in (-1003,-1004,-1006))
    return False

class RecoveryState:
    """Bounded, informational only. Never grants traffic or selects a network."""
    def __init__(self):
        self.ready=False
        self.down=None
        self.count=0
        self.note='initial'
        self.current={}
    def interrupted(self,why,now,clock):
        if not self.ready:return None  # retries aren't new interruptions
        self.ready=False
        self.note=why if why in ('relay','guard','timeout','link','recheck','wifi','wake') else 'link'
        self.down=clock
        if self.note!='recheck':self.count+=1
        self.current=dict(cause=self.note,phase='checking',at=int(now),count=self.count)
        return self.current.copy()
    def sample(self,report,pid,now,clock):
        if (not isinstance(report,dict) or not valid_heartbeat(report,now) or report.get('open') is not True
            or report.get('relayPID')!=pid or type(pid) is not int or pid<=1 or type(report.get('instance')) is not str
            or not re.fullmatch('[0-9]{16,20}',report['instance'])):return None
        if self.ready:return None
        self.ready=True
        elapsed=max(0,int((clock-self.down)*1000)) if self.down is not None else 0
        self.current=dict(cause=self.note,phase='restored' if self.down is not None else 'first',
            at=int(now),count=self.count,elapsed=elapsed,instance=report['instance'])
        self.down=None
        return self.current.copy()

def break_reason(stage,exitcode,watch_down,stall,recheck,changing):
    if changing:return 'wifi'
    if recheck:return 'recheck'
    if watch_down:return 'guard'
    if stall:return 'timeout'
    if isinstance(stage,str) and '唤醒' in stage:return 'wake'
    if isinstance(exitcode,int) and exitcode<0:return 'relay'
    return 'link'


# An observation is never an authorization. Keep a finite, fixed vocabulary
# for local diagnosis. Do not copy arbitrary exception strings or network IDs.
SECURITY_EVENTS=frozenset(('radio requested locked wifi_down wifi_up wifi_change dhcp_start dhcp_auto dhcp_ok dhcp_failed '
    'opened restored recheck wake guard relay timeout link cancelled local_config '
    'host_key auth_denied limit_hint unreachable ssh_heartbeat ssh_closed ssh_failure '
    'dns webrtc ipv6 firewall route identity exit server_policy profile clock proof '
    'direct_approved direct_hold direct_denied daily').split())
TRANSPORT_EVENTS=frozenset(p+'_'+x for p in ('tcp','ssh') for x in ('timeout','refused','reset','eof','other'))
ATTEMPT_EVENTS=TRANSPORT_EVENTS|frozenset(('connected','host_key','auth_denied','limit_hint','unreachable','local_config','cancelled'))
SECURITY_CODES=SECURITY_EVENTS|TRANSPORT_EVENTS

# Optional fixed fields. A malformed observation cannot trigger DHCP, extend
# a lease, or turn a failed check into a success.
CHECK_TARGETS=frozenset(('ns','ptr','ip4','dual','region','web','compare'))
CHECK_REASONS=frozenset(('timeout','tls','transport','upstream','command','permit',
    'invalid','http','cancelled','unknown','evidence','record','rcode','validation'))
QUALITY_BOUNDS={'keyms':(-1,60000),'budget':(0,20000),'rtt':(0,600000),
    'retr':(0,2**40-1),'sent':(0,2**40-1),'tries':(0,3),'checkms':(0,120000),
    'a1':(0,120000),'an':(0,120000),'samples':(1,6),'signal':(-120,-1),
    'rate':(0,100000),'receive':(0,100000),'resend':(0,10000000),'failed':(0,10000000),
    'frames':(0,10000000),'age':(0,30)}
def in_range(k,v):
    lo,hi=QUALITY_BOUNDS[k]
    return type(v) is int and lo<=v<=hi
def check_detail(d):
    if not isinstance(d,dict):return {}
    if (type(d.get('Target')) is not str or d['Target'] not in CHECK_TARGETS or
            type(d.get('Reason')) is not str or d['Reason'] not in CHECK_REASONS):return {}
    times={k:d.get(f) for k,f in (('tries','Attempts'),('checkms','Elapsed'),('a1','FirstMS'),('an','LastMS'))}
    if not all(in_range(k,v) for k,v in times.items()):return {}
    return dict(times,target=d['Target'],issue=d['Reason'])

def radio_summary(raw,now):
    """Short, passive summary only. Ignore unknown log layouts, old or partial data."""
    import datetime,statistics
    if type(raw) is not bytes or not 0<len(raw)<=65536:return {}
    found={}
    for line in raw.splitlines():
        if len(line)>8192:continue
        try:
            row=json.loads(line)
            if type(row) is not dict or not str(row.get('processImagePath','')).endswith('/airportd'):continue
            stamp=row['timestamp']
            if not isinstance(stamp,str) or not re.search(r'[+-]\d{4}$',stamp):continue
            when=datetime.datetime.fromisoformat(stamp[:-2]+':'+stamp[-2:]).timestamp()
            if not 0<=now-when<=22:continue
            message=row['eventMessage']
            if type(message) is not str or 'LQM: rssi=' not in message:continue
            header=message.split('network =',1)[0]
            fields={}
            for dst,src in (('signal','rssi'),('rate','txRate'),('receive','rxRate'),('frames','txFrames'),('failed','txFail'),('resend','txRetrans')):
                hits=re.findall(r'(?:^|\s)'+src+r'=(-?\d{1,8}(?:\.\d{1,3})?)(?:dBm|Mbps)?(?=\s|$)',header)
                if len(hits)!=1:break
                value=round(float(hits[0])*(10 if dst in ('rate','receive') else 1))
                if not in_range(dst,value):break
                fields[dst]=value
            if len(fields)==6:found[when]=fields
        except (ValueError,TypeError,KeyError,OverflowError,OSError):continue
    stamps=sorted(found)[-6:]
    if not stamps or now-stamps[-1]>10:return {}
    out={k:round(statistics.median(found[t][k] for t in stamps)) for k in found[stamps[-1]]}
    return dict(out,samples=len(stamps),age=int(now-stamps[-1]))

def failure_hint(code,issue,retry):
    if code=='ssh_timeout':
        return '握手超时，检查热点质量及服务器响应'
    if code in ('dns','exit'):
        if issue=='timeout':return '传输等待超时，检查无线重传和隧道延迟'
        if issue=='upstream':return '加密解析上游返回错误，保持阻断'
        if issue=='tls':return 'TLS 核验失败，请检查时间与服务器身份'
        if issue=='permit':return '许可已失效，等待重新核验'
    if code in ('auth_denied','host_key','server_policy','identity'):
        return '请核对服务器和本机配置，未恢复直连'
    if retry>=3 and code in ('unreachable','tcp_timeout'):
        return '请确认热点仍可用，按 ⌘5 查看当前地址'
    return ''

def dial_measure(d,pid,now,opened=False):
    if not isinstance(d,dict) or type(d.get('PID')) is not int or d['PID']!=pid:return {}
    if type(d.get('At')) is not int or not -1<=now-d['At']<180:return {}
    if not isinstance(d.get('Code'),str) or d['Code'] not in ATTEMPT_EVENTS:return {}
    if type(d.get('Pinned')) is not bool:return {}
    check=check_detail(d.get('Check')) if d['Code']=='connected' and not opened and d['Pinned'] else {}
    if (d['Code']=='connected')!=opened and not check:return {}
    bounds={'TCP':(-1,604800000),'SSH':(-1,604800000),'First':(-1,604800000),'RX':(0,2**31-1),'TX':(0,2**31-1)}
    if not all(type(d.get(k)) is int and lo<=d[k]<=hi for k,(lo,hi) in bounds.items()):return {}
    out=dict(tcp=d['TCP'],ssh=d['SSH'],first=d['First'],rx=d['RX'],tx=d['TX'],pin=d['Pinned'],reason=d['Code'])
    for k,field in (('keyms','KeyMS'),('budget','LimitMS')):
        if in_range(k,d.get(field)):out[k]=d[field]
    link=d.get('Link')
    if isinstance(link,dict):
        for k,field in (('rtt','RTT'),('retr','Retrans'),('sent','Packets')):
            if in_range(k,link.get(field)):out[k]=link[field]
    out.update(check)
    return out
def event_reason(stage,why,dial):
    if why in ('wifi','recheck','wake','timeout','guard','relay'):return 'wifi_change' if why=='wifi' else why
    if dial and dial.get('reason') in ATTEMPT_EVENTS-{'connected'}:return dial['reason']
    if dial and dial.get('target') in CHECK_TARGETS:
        return 'dns' if dial['target'] in ('ns','ptr') else 'exit'
    text=stage if isinstance(stage,str) else ''
    for code,markers in [
        ('daily',('24 小时已到',)),('wake',('系统唤醒，重新全检',)),('ssh_heartbeat',('SSH 通道失去响应',)),
        ('ssh_closed',('出口 SSH 已中断',)),('host_key',('公钥','指纹')),('auth_denied',('身份验证被拒绝',)),
        ('server_policy',('远端防火墙','服务器规则','服务器配置')),('firewall',('防火墙','PF ','过滤规则')),
        ('webrtc',('WebRTC','STUN')),('ipv6',('IPv6',)),('dns',('DNS','解析','DoH','公网 NS 或 PTR 对照')),
        ('route',('路由','网卡','网络路径','网络位置','Wi-Fi')),('exit',('地区采样','出口不一致','出口国家','出口地址','出口采样','出口核验')),
        ('identity',('签名','完整性','本机组件')),('profile',('配置','凭据','钥匙串')),
        ('clock',('时钟','时区')),('guard',('守护',)),('timeout',('心跳','转发超时')),
        ('ssh_failure',('SSH',)),('proof',('核验','检查','证据'))]:
        if any(w in text for w in markers):return code
    return 'link'

def allowed_event(o):
    if type(o)!=dict or type(o.get('code'))!=str or o['code'] not in SECURITY_CODES:return False
    if type(o.get('at'))!=int or not 0<o['at']<32503680000:return False
    if o.get('wifi') not in ('up','down','unknown') or o.get('filter') not in ('blocked','checked','direct','unknown'):return False
    allowed={'code','at','wifi','filter','ms','tcp','ssh','first','rx','tx','pin','retry'}
    if set(o)-allowed-set(QUALITY_BOUNDS)-{'target','issue'}:return False
    if 'target' in o or 'issue' in o:
        if (type(o.get('target')) is not str or o['target'] not in CHECK_TARGETS or
            type(o.get('issue')) is not str or o['issue'] not in CHECK_REASONS):return False
    if any(k in o and not in_range(k,o[k]) for k in QUALITY_BOUNDS):return False
    for k in ('ms','tcp','ssh','first','rx','tx','retry'):
        if k in o and (type(o[k])!=int or not (-1 if k in ('tcp','ssh','first') else 0)<=o[k]<2**40):return False
    return 'pin' not in o or type(o['pin']) is bool

def event_document(old,new):
    if not allowed_event(new):raise ValueError('invalid diagnostic')
    rows=old if type(old)==list else []
    valid=[o for o in rows[-299:] if allowed_event(o)]
    if valid and new['code']=='wifi_down' and valid[-1]['code']=='wifi_down':
        # Keep the first timestamp of an extended outage.
        return json.dumps(valid,separators=(',',':')).encode('ascii')
    valid.append(new)
    # Even the worst case (300 fully populated observations) has a hard ceiling.
    def encode():return json.dumps(valid,separators=(',',':'),allow_nan=False).encode('ascii')
    data=encode()
    while len(data)>96*1024:
        valid=valid[10:];data=encode()
    return data


def local_radio():
    """On-demand passive diagnostic, not used to authorize or configure networking."""
    import subprocess as sp
    try:
        res=sp.run(['/usr/bin/log','show','--info','--last','22s','--style','ndjson',
            '--predicate','process == "airportd" AND eventMessage CONTAINS "LQM: rssi=" AND eventMessage CONTAINS "txRetrans="'],
            timeout=2.8,check=True,stdout=sp.PIPE,stderr=sp.DEVNULL,stdin=sp.DEVNULL)
        return radio_summary(res.stdout,time.time())
    except (OSError,sp.SubprocessError):return {}

if __name__=='__main__':
    import sys
    if sys.argv[1:]!=['--wifi-summary']:sys.exit(2)
    print(json.dumps(local_radio(),separators=(',',':')))
