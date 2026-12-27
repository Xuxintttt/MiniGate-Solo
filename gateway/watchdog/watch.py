#!/usr/bin/python3 -I
"""Read local sshd events. Never export raw event data, identities or addresses."""
import json, os, re, time, subprocess, tempfile, ipaddress, hashlib, base64
from pathlib import Path
from collections import deque, OrderedDict

HERE=Path(__file__).resolve().parent
OUT=Path('/run/minigate-solo')
POLICY=HERE/'ingress.nft'
TTL=900
WINDOW=600
BURST=5
MAX=4096
REASON=re.compile(r'^(?:(Invalid user) ([\w.@-]{1,64})|(Failed password|Failed publickey) for (?:invalid user )?([\w.@-]{1,64})) from ([a-fA-F0-9:.]+) port ([0-9]{1,5})(?: ssh2(?:: [a-zA-Z0-9@._+-]+ SHA256:[a-zA-Z0-9+/=]{43,44})?)?(?: \[preauth\])?$')
GOOD=re.compile(r'^Accepted publickey for (\S+) from ([a-fA-F0-9:.]+) port \d+ ssh2: ED25519 (SHA256:[a-zA-Z0-9+/]{43})$')
def trusted_ip(s):
    try:
        a=ipaddress.ip_address(s)
        if a.is_multicast or a.is_loopback or a.is_unspecified or a.is_link_local:return ''
        if a.version==6 and a.ipv4_mapped:a=a.ipv4_mapped
        return str(a)
    except ValueError:return ''
def stamp():return int(time.time())
def nft(text,check=False):
    p=subprocess.run(['/usr/sbin/nft']+(['-c'] if check else [])+['-f','-'],input=text.encode(),stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,timeout=4)
    return p.returncode==0
def query(*args):
    p=subprocess.run(['/usr/sbin/nft','-j',*args],capture_output=True,timeout=4)
    if p.returncode:return None
    return json.loads(p.stdout)['nftables']
def install():
    # The replacement is a single transaction. No global flush. After a daemon
    # restart timed restrictions are cleared; successful logins are re-seeded.
    present=query('list','table','inet','mgs_input')
    t=('delete table inet mgs_input\n' if present is not None else '')+POLICY.read_text()
    if not nft(t,True) or not nft(t):raise RuntimeError('input table installation failed')
def control(addr,deny):
    name='quiet4' if ipaddress.ip_address(addr).version==4 else 'quiet6'
    verb='add' if deny else 'delete'
    return nft(f'{verb} element inet mgs_input {name} {{ {addr} }}\n')
def bounded(store,key,val):
    if key not in store and len(store)>=MAX:store.popitem(last=False)
    store[key]=val;store.move_to_end(key)
def known_keys():
    c=json.loads((HERE/'trusted.json').read_bytes())
    if set(c)!={'root','mgsolo'} or len(set(c.values()))!=2 or not all(re.fullmatch(r'SHA256:[A-Za-z0-9+/]{43}',x) for x in c.values()):raise ValueError('bad registry')
    return c

class Watch:
    def __init__(self,keys,apply):
        self.keys=keys;self.apply=apply
        self.good=OrderedDict();self.bad=OrderedDict();self.quiet=OrderedDict();self.dups=OrderedDict()
        self.stats=dict(version=1,since=stamp(),failed=0,invalid=0,penalties=0,blocked=0,active=0,
            mac=0,admin=0,unknown=0,other=0,maxstart=0,errors=0,lastAlert=0,lastMac=0,lastAdmin=0)
    def prune(self,t):
        for d in (self.good,self.quiet,self.dups):
            for k in [k for k,v in d.items() if t>=v]:d.pop(k,None)
        for ip in [k for k,v in self.bad.items() if not v or v[-1]<=t-WINDOW]:self.bad.pop(ip,None)
    def success(self,ip,t):
        if not ip:return
        bounded(self.good,ip,t+86400)
        self.bad.pop(ip,None)
        if ip in self.quiet and self.quiet[ip]>t:
            if not self.apply(ip,False):
                self.stats['errors']+=1;return
        self.quiet.pop(ip,None)
    def feed(self,msg,pid,t,replay=False):
        if not isinstance(msg,str) or len(msg)>1800:return
        a=GOOD.fullmatch(msg)
        st=self.stats
        if a and a[1] in self.keys and self.keys[a[1]]==a[3]:
            self.success(trusted_ip(a[2]),t)
            if not replay:
                key='mac' if a[1]=='mgsolo' else 'admin'
                st[key]+=1;st['last'+key.title()]=stamp()
            return
        if replay:return
        if msg.startswith('Accepted '):
            if msg.startswith('Accepted password '):st['other']+=1
            else:st['unknown']+=1;st['lastAlert']=stamp()
            return
        if 'past MaxStartups' in msg and 'drop connection' in msg:
            st['maxstart']+=1;return
        v=REASON.fullmatch(msg)
        if not v:return
        ip=trusted_ip(v[5])
        if not ip:return
        # Count invalid-user and authentication failures separately, but an
        # invalid-user message plus its matching failure is just one strike.
        if v[1]:
            st['invalid']+=1
            bounded(self.dups,(pid,ip,v[6]),t+120)
        else:
            st['failed']+=1
            if self.dups.pop((pid,ip,v[6]),0)>t:return
        if self.good.get(ip,0)>t or self.quiet.get(ip,0)>t:return
        seq=self.bad.get(ip,deque(maxlen=BURST))
        while seq and seq[0]<=t-WINDOW:seq.popleft()
        seq.append(t);bounded(self.bad,ip,seq)
        if len(seq)>=BURST:
            self.bad.pop(ip,None)
            if len(self.quiet)>=MAX or not self.apply(ip,True):
                st['errors']+=1;return
            st['penalties']+=1;bounded(self.quiet,ip,t+TTL)
    def snapshot(self,t):
        self.prune(t)
        return dict(self.stats,updated=stamp(),active=len(self.quiet))

def atomic(data):
    raw=json.dumps(data,separators=(',',':')).encode()
    fd,n=tempfile.mkstemp(dir=OUT)
    try:
        with os.fdopen(fd,'wb') as f:
            f.write(raw);f.flush();os.fchmod(f.fileno(),0o644)
        os.replace(n,OUT/'metrics.json')
    finally:
        if os.path.exists(n):os.unlink(n)

def main():
    from systemd import journal
    import datetime
    os.umask(0o077)
    w=Watch(known_keys(),control)
    r=journal.Reader()
    r.add_match(_EXE='/usr/sbin/sshd')
    r.seek_realtime(datetime.datetime.now(datetime.timezone.utc)-datetime.timedelta(minutes=60))
    install()
    last=0;started=stamp()
    while True:
        for _ in range(400):
            row=r.get_next()
            if not row:break
            if row.get('_COMM')!='sshd':continue
            msg=row.get('MESSAGE','')
            old=int(row['__REALTIME_TIMESTAMP'].timestamp())<started
            if old and not str(msg).startswith('Accepted publickey '):continue
            w.feed(msg,row.get('_PID'),time.monotonic(),old)
        now=time.monotonic()
        if now-last>=8:
            counter=query('list','counter','inet','mgs_input','limited')
            if counter is None:raise RuntimeError('missing admission counter')
            w.stats['blocked']=next(v['counter']['packets'] for v in counter if 'counter' in v)
            atomic(w.snapshot(now));last=now
        if not row:r.wait(1000000)
if __name__=='__main__':main()

