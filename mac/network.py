#!/usr/bin/python3 -I
"""Network editor. Unprivileged stdin bridge and root-only profile functions."""
import base64, contextlib, ipaddress, json, os, plistlib, pwd, re, resource, secrets
import select, stat, subprocess as sp, sys, tempfile, time
from pathlib import Path

ROOT=Path('/Library/MiniGateSolo')
OWNER=Path('/Library/MiniGatePanelActions/Owner.uid')
AUTH=b'[MGS-NETWORK-AUTH]'
INPUT=b'[MGS-NETWORK-INPUT]'
SAVED=('CredentialSlot','Endpoint','ExitMasked','Country','Zone','DeviceAuth')
FIELDS={'Host','Exit','Country','ServerKey','ServerUser','Password','Zone'}
class SetupError(ValueError):pass
def need(ok,note):
    if not ok:raise SetupError(note)

def parse(request,preflight=False):
    fields=FIELDS-{'ServerKey'} if preflight else FIELDS
    need(type(request) is dict and set(request)==fields and all(type(v) is str for v in request.values()),'请完整填写网络配置')
    r=request.copy()
    for name in ('Host','Exit'):
        try:
            ip=ipaddress.IPv4Address(r[name])
            need(ip.is_global and not ip.is_multicast and str(ip)==r[name],'地址无效')
        except ValueError:
            raise SetupError('入口和固定出口必须是公网 IPv4 地址') from None
    need(r['Exit']!=r['Host'],'服务器入口和固定出口须使用不同的 IPv4')
    need(re.fullmatch('[A-Z]{2}',r['Country']) and r['Country'] not in ('CN','XX','ZZ'),'请核对出口国家或地区代码')
    need(re.fullmatch(r'[a-zA-Z0-9_][a-zA-Z0-9_.-]{0,62}',r['ServerUser']),'SSH 用户名格式无效')
    need(0<len(r['Password'].encode())<=2048 and not any(c in r['Password'] for c in '\0\n\r'),'请核对服务器密码')
    if not preflight:
        key=r['ServerKey']
        need(re.fullmatch('SHA256:[a-zA-Z0-9+/]{43}',key) and
             base64.b64encode(base64.b64decode(key[7:]+'=')).decode().rstrip('=')==key[7:],
             '请从可信渠道核对 SSH 主机公钥指纹，需为完整 SHA256 格式')
    zone=r.pop('Zone')
    need(0<len(zone)<=125 and re.fullmatch(r'[a-zA-Z0-9_+-]+(?:/[a-zA-Z0-9_+-]+)*',zone)
         and zone not in ('Local','localtime','posixrules'),'请使用有效的 IANA 时区')
    r.update(Mode='cage',Version='2.1.0',Port=22)
    a,b,_,d=r['Exit'].split('.')
    return r,dict(Zone=zone,Country=r['Country'],Endpoint=r['Host'],ExitMasked=f'{a}.{b}.•••.{d}')
def settings(m):
    return {name:m[name] for name in SAVED if name in m}

def time_zone_ready(zone):
    try:
        zonefile=Path('/usr/share/zoneinfo')/zone
        need(zonefile.is_file() and os.path.realpath('/etc/localtime').endswith('/'+zone),
             '请先将系统时区设为 '+zone+'，或核对配置中的时区')
        timed=Path('/var/db/timed/Library/Preferences/com.apple.timed.plist')
        need(plistlib.loads(timed.read_bytes()).get('TMAutomaticTimeZoneEnabled') is False,
             '请先在「系统设置 → 通用 → 日期与时间」关闭自动设置时区')
    except (OSError,plistlib.InvalidFileException):
        raise SetupError('未读到系统时区状态，请检查日期与时间设置') from None

def new_identity(root,uid,call,trusted):
    need(trusted(OWNER) and OWNER.read_text().strip()==str(uid),'当前账户与首次安装账户不符')
    dev=re.search(r'interface: (en[0-9]+)',call('route','-n','get','default'))
    need(dev,'请连接 Wi-Fi 并关闭其他 VPN')
    # Local installation identity only. Never turn on SSH or publish the key.
    with tempfile.TemporaryDirectory(dir=root/'Private') as tmp:
        path=Path(tmp)/'identity'
        call('/usr/bin/ssh-keygen','-q','-t','ed25519','-N','','-C','MiniGate Solo','-f',path)
        key=call('/usr/bin/ssh-keygen','-lf',path.with_suffix('.pub'),'-E','sha256').split()[1]
    return dict(ID=secrets.token_hex(16),UID=uid,User=pwd.getpwuid(uid).pw_name,Version='2.1.0',
                Original='Automatic',Key=key,Nic=dev[1],ManagementPeer='0.0.0.0',TrustedLAN='',Management=False)

def configure(request,uid,root,call,atomic,trusted,snapshot,machine,guard,approval=None,automatic=False):
    path=root/'machine.json'
    box=root/'NodeBox'
    private=root/'Private'
    need(not path.is_symlink() and (not path.exists() or trusted(path)),'本机配置权限异常')
    old=machine() if path.exists() else None
    if old:
        need(old['UID']==uid and old['User']==pwd.getpwuid(uid).pw_name,'当前用户与安装用户不符')
    prior=None
    if old and old.get('HasPrevious'):
        token=old.get('PreviousID','')
        need(re.fullmatch('[a-f0-9]{32}',token),'上次配置编号异常')
        prior=private/('network-'+token+'.json')
        need(trusted(prior,private=True),'找不到上次配置')
    previous=json.loads(prior.read_bytes()) if prior else {}
    need(type(previous) is dict and set(previous)<=set(SAVED),'上次配置异常')
    undo=request=={'Action':'previous'}
    if undo:
        need(previous and old,'没有可切换的上一组配置')
        values=previous
    else:
        node,values=parse(request)
        values['CredentialSlot']=secrets.token_hex(16)
    if approval is not None:
        need(automatic and not undo and values['Zone']=='Asia/Seoul' and values['Country']=='KR','授权与节点配置不匹配')
        check_approval(approval)
        node['Enrollment']=approval['Tx']
    time_zone_ready(values['Zone'])
    base=old.copy() if old else new_identity(root,uid,call,trusted)
    for name in SAVED+('PreviousID','HasPrevious','SystemLang','SystemRegion','Language','WebLang','Region'):
        base.pop(name,None)
    base.update(values)
    candidate=snapshot(base)
    previousFile=None
    if old:
        candidate.update(HasPrevious=True,PreviousID=secrets.token_hex(16))
        previousFile=private/('network-'+candidate['PreviousID']+'.json')
    created=None
    replaced=False
    try:
        if not undo:
            raw=json.dumps(node,ensure_ascii=False,separators=(',',':')).encode()
            need(len(raw)<16384,'配置内容过长')
            call(box,'init',values['CredentialSlot'],stdin=raw)
            created=values['CredentialSlot']
            del raw,node
        if 'CredentialSlot' in values:call(box,'check',values['CredentialSlot'])
        else:call(root/'KeyBox','check')
        if previousFile:atomic(previousFile,settings(old))
        need(os.stat('/dev/console').st_uid==uid,'登录用户已更改')
        # solo.py holds the control mutex and has refused all active transitions.
        atomic(path,candidate,0o644)
        replaced=True
        guard('check')
        call(root/'Relay','--verify')
        need(os.stat('/dev/console').st_uid==uid,'登录用户已更改')
        intent=private/'setup-intent.json'
        if approval is not None:
            atomic(intent,dict(approval,Slot=created,Expires=int(time.time())+120))
        else:
            intent.unlink(missing_ok=True)
    except BaseException:
        if replaced:
            if old:atomic(path,old,0o644)
            else:path.unlink(missing_ok=True)
        if created:
            with contextlib.suppress(Exception):call(box,'remove',created)
        if previousFile:previousFile.unlink(missing_ok=True)
        raise
    if prior:
        with contextlib.suppress(OSError):prior.unlink()
        stale=previous.get('CredentialSlot')
        if stale and stale not in (old.get('CredentialSlot'),values.get('CredentialSlot')):
            try:call(box,'remove',stale)
            except Exception:
                if not automatic:print('更早的钥匙串项未清除，请联系管理员。')
    if automatic:return
    print(('已切回上一组配置。' if undo else '已保存网络配置。')+'本机校验通过，尚未联网核验。点「连接境外网络」后执行 11 项检查。')

# Seoul enrollment uses line-delimited pipes. Only the four server fields are
# passed to the Go preflight. AdminPassword never leaves the local verifier.
def seoul_request(r):
    keys={'Host','Exit','ServerUser','Password'}
    need(type(r) is dict and set(r)==keys and all(type(v) is str for v in r.values()),'请填写管理 IP、出口 IP、服务器账号和密码')
    # Validate the common fields before starting any SSH session.
    parse(dict(r,Country='KR',Zone='Asia/Seoul'),preflight=True)

def read_line(fd,timeout,limit=4096):
    deadline=time.monotonic()+timeout
    line=bytearray()
    while len(line)<limit:
        left=deadline-time.monotonic()
        need(left>0 and select.select([fd],[],[],left)[0],'确认超时，未继续服务器初始化')
        chunk=os.read(fd,1)
        need(chunk,'操作已取消或连接已结束')
        if chunk==b'\n':return bytes(line)
        line.extend(chunk)
    raise SetupError('授权消息超长')

def write_pipe(fd,data):
    view=memoryview(data)
    while view:
        n=os.write(fd,view)
        need(n>0,'本机授权管道已关闭')
        view=view[n:]

def event(kind,**fields):
    print(json.dumps(dict(Kind=kind,**fields),ensure_ascii=False,separators=(',',':')),flush=True)

def check_approval(approved):
    need(type(approved) is dict and set(approved) in ({'Tx','Hash'},{'Tx','Hash','Package'}) and type(approved.get('Package',False)) is bool and
         re.fullmatch(r'[a-f0-9]{32}',approved['Tx']) and
         re.fullmatch(r'[a-f0-9]{64}',approved['Hash']),'服务器变更尚未获准')

def review(request,uid,root,call,trusted,snapshot,machine):
    seoul_request(request)
    time_zone_ready('Asia/Seoul')
    if (root/'machine.json').exists():
        identity=machine()
        need(identity['UID']==uid and identity['User']==pwd.getpwuid(uid).pw_name,'请使用本机安装账户')
    else:
        identity=new_identity(root,uid,call,trusted)
    identity.update(Endpoint=request['Host'],Zone='Asia/Seoul')
    bind=snapshot(identity)['Mac']
    p=sp.Popen([root/'Relay','--review-server'],cwd='/',stdin=sp.PIPE,stdout=sp.PIPE,stderr=sp.DEVNULL,bufsize=0)
    try:
        wire=json.dumps(dict(request,Bind=bind),ensure_ascii=False,separators=(',',':')).encode()
        write_pipe(p.stdin.fileno(),wire+b'\n')
        del wire
        pin=''
        previous=None
        for kind in ('fingerprint','plan','approved'):
            msg=json.loads(read_line(p.stdout.fileno(),55))
            need(isinstance(msg,dict),'服务器预检返回格式错误')
            if msg.get('Kind')=='error':
                raise SetupError(str(msg.get('Message','服务器预检未通过'))[:180])
            need(msg.get('Kind')==kind,'服务器确认顺序异常')
            if kind=='approved':
                need(p.wait(timeout=5)==0 and msg['Key']==pin,'服务器主机指纹已变化')
                approval=None
                if not previous['Existing']:
                    approval=dict(Tx=msg['Tx'],Hash=msg['Hash'])
                    need(msg.get('Package',False)==previous['Package'],'依赖变更与授权内容不一致')
                    if previous['Package']:approval['Package']=True
                    check_approval(approval)
                else:
                    need(not msg.get('Tx') and not msg.get('Hash'),'已有服务器不能重复初始化')
                return dict(request,ServerKey=pin,Country='KR',Zone='Asia/Seoul'),approval
            if kind=='fingerprint':
                pin=msg['Key']
                need(re.fullmatch('SHA256:[a-zA-Z0-9+/]{43}',pin),'SSH 主机指纹格式错误')
                event(kind,Key=pin,Algorithm=msg['Algorithm'])
            else:
                previous=msg
                need(type(msg.get('Existing')) is bool and type(msg.get('Package')) is bool,'预检信息不完整')
                event(kind,Existing=msg['Existing'],Package=msg['Package'],NIC=msg['NIC'],Stale=msg.get('Stale') is True)
            answer=read_line(0,120,64)
            need(answer==(kind+'-accepted').encode(),'已取消，服务器和本机配置均未更改')
            need(os.stat('/dev/console').st_uid==uid and not (root/'enabled').exists() and
                 call('networksetup','-getcurrentlocation')=='Automatic','本机网络位置或登录用户已变化')
            write_pipe(p.stdin.fileno(),answer+b'\n')
        raise SetupError('服务器授权未完成')
    finally:
        p.stdin.close()
        if p.poll() is None:
            try:p.wait(timeout=2)
            except sp.TimeoutExpired:
                p.terminate()
                with contextlib.suppress(sp.TimeoutExpired):p.wait(timeout=3)
        p.stdout.close()

def wizard_io(p,data):
    write_pipe(p.stdin.fileno(),data+b'\n')
    data[:]=b'\0'*len(data)
    prompts=['fingerprint','plan']
    while True:
        raw=read_line(p.stdout.fileno(),92)
        try:msg=json.loads(raw)
        except (ValueError,UnicodeError):
            text=raw.decode('utf-8','replace').strip()
            raise SetupError(text if text and not text.isascii() and len(text)<=200 else '服务器配置未完成，请查看网络面板') from None
        need(type(msg) is dict,'服务器消息异常')
        kind=msg.get('Kind')
        if kind=='error':
            raise SetupError(str(msg.get('Message','服务器初始化已停止'))[:220])
        if kind=='started':
            need(not prompts and p.wait(timeout=10)==0,'授权状态未确认，请查看面板')
            event('started')
            return
        need(prompts and kind==prompts.pop(0),'未知确认请求')
        write_pipe(1,raw+b'\n')
        answer=read_line(0,121,64)
        if answer!=(kind+'-accepted').encode():
            write_pipe(p.stdin.fileno(),b'cancel\n')
            raise SetupError('已取消，未修改服务器或切换网络')
        write_pipe(p.stdin.fileno(),answer+b'\n')


def panel():
    wizard=sys.argv[1:]==["--seoul"]
    resource.setrlimit(resource.RLIMIT_CORE,(0,0))
    need(os.getuid()>=501 and os.getuid()==os.stat('/dev/console').st_uid and
         Path(__file__).resolve()==ROOT/'network.py' and (wizard or sys.argv[1:]==['--panel']) and
         stat.S_ISFIFO(os.fstat(0).st_mode),'请从已安装的面板配置网络')
    for path in (ROOT,ROOT/'solo.py',ROOT/'network.py'):
        s=path.lstat()
        need(not s.st_uid and not s.st_mode&0o022 and
             (stat.S_ISDIR(s.st_mode) if path==ROOT else stat.S_ISREG(s.st_mode)),'本机配置组件需要修复')
    need(not (ROOT/'enabled').exists(),'连接保护中，请先正常断开')
    data=bytearray(read_line(0,12,24577) if wizard else sys.stdin.buffer.read(24577))
    need(0<len(data)<=24576,'配置内容过长')
    r=json.loads(data)
    need(type(r) is dict and type(r.get('AdminPassword')) is str,'请填写本机登录密码')
    password=bytearray(r.pop('AdminPassword').encode())
    need(0<len(password)<=1024 and all(x not in password for x in (0,10,13)),'请核对本机登录密码')
    if wizard or r!={'Action':'previous'}:
        if wizard:seoul_request(r)
        else:parse(r)
        need(password!=r['Password'].encode(),'请为服务器和本机使用不同的密码')
    del r
    p=sp.Popen(['/usr/bin/sudo','-k','-S','-p',AUTH.decode(),'--','/usr/bin/python3','-I',ROOT/'solo.py','seoul' if wizard else 'configure'],
        cwd='/',env={'PATH':'/usr/bin:/usr/sbin:/bin:/sbin','LC_ALL':'C'},stdin=sp.PIPE,stdout=sp.PIPE,stderr=sp.STDOUT,bufsize=0)
    try:
        buf=b'';sent=False;deadline=time.monotonic()+24
        while time.monotonic()<deadline:
            if not select.select([p.stdout],[],[],.5)[0]:continue
            part=os.read(p.stdout.fileno(),1024)
            if not part:
                msg=buf.decode('utf8','replace').strip()
                raise SetupError(msg if msg and len(msg)<200 and not msg.isascii() else '授权未通过，未切换网络')
            buf+=part
            if buf.endswith(AUTH):
                need(not sent,'本机管理员登录密码错误')
                p.stdin.write(password);p.stdin.write(b'\n')
                sent=True;buf=b''
            elif buf.endswith(INPUT):
                if wizard:
                    password[:]=b'\0'*len(password)
                    return wizard_io(p,data)
                result=p.communicate(input=data,timeout=75)[0][:1024].decode('utf8','replace').strip()
                need(p.returncode==0,result if result and len(result)<250 else '本机未能核对配置')
                print(result)
                return
            need(len(buf)<=2048,'未能取得管理员授权')
        raise SetupError('本机授权超时')
    finally:
        for b in (data,password):b[:]=b'\0'*len(b)
        if not p.stdin.closed:p.stdin.close()
        if p.poll() is None:
            with contextlib.suppress(sp.TimeoutExpired):p.wait(timeout=4)
        p.stdout.close()
def report_failure(text):
    if sys.argv[1:]==['--seoul']:event('error',Message=text[:250])
    else:print(text[:250],file=sys.stderr)
    sys.exit(1)

if __name__=='__main__':
    try:panel()
    except SetupError as e:report_failure(str(e))
    except Exception:report_failure('本机网络配置未完成，请检查面板状态。')
