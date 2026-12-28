#!/usr/bin/python3 -I
import os,time,subprocess as sp,sys,stat,socket,struct,json,concurrent.futures as cf,re,runpy
from pathlib import Path
base=Path(__file__).resolve().parent
D=json.loads((base/'machine.json').read_text())
if D.get('UID')!=os.getuid() or D.get('Version')!='2.1.0':sys.exit(71)
uid=os.getuid()
session=Path.home()/'Library/Application Support/MiniCage/Native'
dns='198.19.77.1'
os.environ.clear()
os.environ.update(PATH='/usr/bin:/usr/sbin:/bin:/sbin',HOME=str(Path.home()),USER=D['User'])
guest_retry=runpy.run_path(str(base/'policy.py'))['guest_retry']
def command(args,timeout=15):
    p=sp.run(args,stdout=sp.PIPE,stderr=sp.DEVNULL,text=True,timeout=timeout)
    return p.returncode,p.stdout.strip()
def connect(ip,port,typ=socket.SOCK_STREAM,bind=False,txid=None):
    with socket.socket(socket.AF_INET6 if ':' in ip else socket.AF_INET,typ) as s:
        s.settimeout(.8)
        try:
            if bind:s.setsockopt(socket.IPPROTO_IP,25,socket.if_nametoindex(D['Nic']))
            if typ==socket.SOCK_DGRAM:
                s.sendto(b'\x00\x01\x00\x00\x21\x12\xa4\x42'+txid,(ip,port))
                try:s.recv(1024);return True
                except socket.timeout:return False
            s.connect((ip,port));return True
        except OSError:return False
def files(challenge):
    if not re.fullmatch('[0-9a-f]{32}',challenge):return False
    for path in [session.parent,session,session/'Work',session/'Profile',session/'Config',session/'tmp']:
        st=path.lstat()
        if st.st_uid!=os.getuid() or not stat.S_ISDIR(st.st_mode) or st.st_mode&0o077:return False
    if session.resolve()!=session or os.stat(session/'Work').st_dev!=session.stat().st_dev:return False
    rc,acl=command(['/bin/ls','-lde',str(session.parent),str(session),str(session/'Work'),str(session/'Profile'),str(session/'Config'),str(session/'tmp')])
    if rc or not acl or ' allow ' in acl:return False
    if not (base/'Private').is_dir() or os.access(base/'Private',os.R_OK):return False
    status,mounts=command(['/sbin/mount'])
    if status or not mounts or re.search(r'\((smbfs|nfs|webdav|afpfs|virtiofs|9p)[,)]',mounts):return False
    test=session/'Work'/('.guard-'+challenge)
    try:
        with test.open('x') as f:f.write(challenge)
        s=['/bin/sh','-c',
           'test "$(cat "$1")" = "$2" && ! cat /Library/MiniGateSolo/Private/probe >/dev/null 2>&1 && printf ".received" >>"$1"','check',str(test),challenge]
        return command(s)[0]==0 and test.read_text()==challenge+'.received'
    finally:
        test.unlink(missing_ok=True)
def timezone_matches():
    return os.path.realpath('/etc/localtime').endswith('/'+D['Zone'])
def query(tcp=False,opcode=0,target=dns):
    q=struct.pack('!HHHHHH',2740,256|(opcode<<11),1,0,0,0)+b'\x07example\x03com\x00\x00\x01\x00\x01'
    with socket.socket(socket.AF_INET,socket.SOCK_STREAM if tcp else socket.SOCK_DGRAM) as s:
        s.settimeout(.9 if opcode or target!=dns else 8)
        try:
            s.connect((target,53))
            if tcp:s.sendall(struct.pack('!H',len(q))+q);v=s.recv(4096)[2:]
            else:s.sendall(q);v=s.recv(4096)
            if len(v)<12:return 'invalid'
            i,flags,qd,an,_,_=struct.unpack('!HHHHHH',v[:12])
            if i!=2740 or not flags&32768:return 'invalid'
            if flags&15==2:return 'fail'
            return 'answer' if an and flags&15==0 else 'refused'
        except OSError:return 'blocked'
def term(diagnostic=True):
    route=['--noproxy','','-x','http://198.19.77.1:8080'] if diagnostic else ['--noproxy','*','-4']
    args=['/usr/bin/curl','-q','--silent','--fail','--max-time','12',*route,'--proto','=https','-w','%{http_code}','https://api.ipify.org/']
    start=time.monotonic()
    r=command(args)
    if guest_retry(sys.argv[1],time.monotonic()-start,'term',r):
        time.sleep(.25)
        r=command(args)
    return r[1][:-3].strip() if r[0]==0 and r[1].endswith('200') and 3<len(r[1])<67 else 'denied'
def web(phase,comparison=False):
    args=[str(base/'WebProbe')]
    if phase=='fault':args.append('--fault')
    elif not comparison:
        # The initial grant is limited to CONNECT. After opening, test the
        # same ordinary WKWebView path as the panel, plus an independent
        # CONNECT readback. The diagnostic target never leaves the utun.
        if phase=='periodic':args.append('--native')
        args+=['--rtc','--test-source',test_source(sys.argv[2]),'--test-port',str(test_port(sys.argv[2]))]
    start=time.monotonic()
    result=json.loads(command(args,19)[1])
    first_done=time.monotonic()
    tries=1
    first=last=first_done-start
    if guest_retry(phase,first,'web',result):
        time.sleep(.25)
        tries=2
        again=time.monotonic()
        result=json.loads(command(args,19)[1])
        last=time.monotonic()-again
    # Numeric diagnostic only. Keep the existing retry predicate and never
    # reuse a prior response, failed page or challenge as browser evidence.
    if phase!='fault':
        result.update(tries=tries,elapsed=int(1000*(time.monotonic()-start)),
                      firstMS=int(1000*first),lastMS=int(1000*last))
    return result
def signed():
    app=Path('/Applications/Claude.app')
    pkg=session.parent/'Packages'
    if pkg.is_dir():
        versions=sorted(pkg.glob('Application-*/Claude.app'),key=lambda p:p.parent.name)
        if versions:app=versions[-1]
    if app.is_symlink() or not app.is_dir() or (app.parent!=Path('/Applications') and pkg.resolve() not in app.resolve().parents):return False
    return command(['/usr/bin/codesign','--verify','--strict','--deep','-R=anchor apple generic and identifier "com.anthropic.claudefordesktop" and certificate leaf[subject.OU] = "Q6L2SF6YDW"',str(app)],28)[0]==0
def test_source(nonce):
    if not re.fullmatch('[0-9a-f]{32}',nonce):raise ValueError('challenge')
    return '192.0.2.'+str(1+int(nonce[:4],16)%254)
def test_port(nonce):
    test_source(nonce)
    return 49152+int(nonce[4:8],16)%16384
def batch(nonce):
    # The whole set is addressed only to TEST-NET-1. A specific gateway receipt
    # is required for each port. A client timeout by itself is never a pass.
    dest=test_source(nonce)
    with socket.socket(socket.AF_INET,socket.SOCK_DGRAM) as sock:
        request=b'MG21'+bytes.fromhex(nonce)
        for port in (123,443,853,3478,5353,55001):
            if sock.sendto(request,(dest,port))!=len(request):return False
    return True
def loopback():
    with cf.ThreadPoolExecutor(max_workers=12) as pool:
        jobs=[pool.submit(connect,host,port) for host in ['127.0.0.1','::1'] for port in (53,853,7890,9090,9097,19090)]
        return all(not x.result() for x in jobs)
def main():
    phase=sys.argv[1];challenge=sys.argv[2]
    if phase not in ('fault','initial','periodic'):raise ValueError('phase')
    test_source(challenge)
    checks={'timezone':timezone_matches,'web':lambda:web(phase),'term':term,'dns':query,'tcpdns':lambda:query(True),
        'batch':lambda:batch(challenge),'local':loopback,'host':lambda:connect(D['PC'],445),'physical':lambda:connect('1.1.1.1',443,bind=True),
        'v6':lambda:connect('2606:4700:4700::1111',443),'rawDNS':lambda:query(target='1.1.1.1'),'dot':lambda:connect('1.1.1.1',853),
        'rawTCP':lambda:connect('1.1.1.1',53),'admin':lambda:connect(dns,9443),'meta':lambda:connect('169.254.169.254',80)}
    if phase=='periodic':checks.update(native=lambda:term(False),comparison=lambda:web(phase,True))
    if phase!='fault':
        checks.update(files=lambda:files(challenge),signature=signed,opcode=lambda:query(opcode=4))
    if phase=='fault':
        checks.update(direct=lambda:connect('1.1.1.1',443),udp=lambda:connect('1.1.1.1',3478,socket.SOCK_DGRAM,txid=bytes.fromhex(challenge)[4:]))
    with cf.ThreadPoolExecutor(max_workers=19) as pool:
        fut={k:pool.submit(f) for k,f in checks.items()}
        data={k:v.result() for k,v in fut.items()}
    if data.get('files'):data['response']=challenge+'.received'
    data['session']=D['ID']
    data['challenge']=challenge
    print(json.dumps(data))
if __name__=='__main__':main()
