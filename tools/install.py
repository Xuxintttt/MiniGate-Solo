#!/usr/bin/python3 -I
"""Install or refresh system components. Updating never selects Automatic."""
import os,sys,json,hashlib,subprocess as sp,stat,tempfile,plistlib,fcntl,time
from pathlib import Path
os.environ.clear()
os.environ.update(PATH='/usr/bin:/bin:/sbin:/usr/sbin',LC_ALL='C',HOME='/var/root')
os.umask(0o077)
dst=Path('/Library/MiniGateSolo')
service='local.minigate.solo'
label=service+'.plist'
job=Path('/Library/LaunchDaemons')/label
private=dst/'Private'
files=set(['Identity', 'Inventory', 'KeyBox', 'NodeBox', 'network.py', 'WebProbe', 'browser.js', 'cleanup.py', 'guard.py', 'guest.py', 'local.minigate.solo.plist', 'location', 'policy.py', 'release.py', 'runtime/psutil/__init__.py', 'runtime/psutil/_common.py', 'runtime/psutil/_ntuples.py', 'runtime/psutil/_psosx.py', 'runtime/psutil/_psposix.py', 'runtime/psutil/_psutil_osx.abi3.so', 'solo.py', 'Relay'])
def check(flag,msg):
    if not flag:sys.exit('检查失败 · '+msg)
def safe(p,directory=False):
    s=p.lstat()
    return s.st_uid==0 and (stat.S_ISDIR(s.st_mode) if directory else stat.S_ISREG(s.st_mode)) and not s.st_mode&0o022
def store(p,b,mode):
    fd,temp=tempfile.mkstemp(dir=p.parent)
    with os.fdopen(fd,'wb') as f:
        f.write(b);os.fchmod(f.fileno(),mode);os.fchown(f.fileno(),0,0);f.flush();os.fsync(f.fileno())
    os.replace(temp,p)
def cmd(*args):
    return sp.run(args,stdout=sp.DEVNULL,stderr=sp.DEVNULL).returncode
protected=len(sys.argv)==4 and sys.argv[3]=='--protected-update'
check(os.getuid()==0 and (protected or len(sys.argv)==3),'需要管理员授权及构建摘要')
control=open('/private/var/run/minigate-solo.control.lock','a')
fcntl.flock(control,fcntl.LOCK_EX|fcntl.LOCK_NB)
stage=Path(sys.argv[1])
def digest(b):return hashlib.sha256(b).hexdigest()
manifest=(stage/'manifest.json').read_bytes()
check(digest(manifest)==sys.argv[2],'清单摘要')
pins=json.loads(manifest)
check(set(pins)==files,'文件清单')
contents={name:(stage/name).read_bytes() for name in files}
for k,data in contents.items():
    check(digest(data)==pins[k],k)
    if k.endswith('.py'):compile(data,k,'exec')
check(plistlib.loads(contents[label])['Label']==service,'服务名称')
def check_closed():
    check(sp.check_output(['/usr/sbin/networksetup','-getcurrentlocation']).strip()==b'MiniGateSolo','受控位置未保持')
    check(cmd('/usr/bin/python3','-I',dst/'guard.py','lock')==0,'安装前关闭外网失败')
    check(b'Status: Enabled' in sp.check_output(['/sbin/pfctl','-si'],stderr=sp.DEVNULL),'保护未启动')
    rules=sp.check_output(['/sbin/pfctl','-a','com.apple/000.MiniGateSolo','-sr'],stderr=sp.DEVNULL)
    check(b'utun' not in rules and rules.strip().endswith(b'block drop quick all'),'拒绝规则不符')
if protected:
    check(job.exists() and safe(dst,True) and safe(private,True) and safe(job),'仅能更新原单机版')
    check(safe(dst/'enabled') and safe(private/'before.json') and safe(private/'ready') and not (dst/'stop').exists(),'必须保留受控模式和原始备份')
    old=json.loads((dst/'manifest.json').read_bytes())
    check(safe(dst/'manifest.json') and 'guard.py' in old and 'policy.py' in old,'已安装版本的清单')
    for n in old:
        check(n in files and safe(dst/n) and digest((dst/n).read_bytes())==old[n],'原组件摘要')
    check_closed()
if dst.exists():
    check(safe(dst,True) and (dst/'manifest.json').is_file() and safe(dst/'manifest.json'),'安装位置已被占用')
    check(protected or (not (dst/'enabled').exists() and not (private/'before.json').exists()),'请先主动断开再更新')
    if (dst/'machine.json').exists():
        check((dst/'KeyBox').read_bytes()==contents['KeyBox'],'请保留原钥匙串工具')
        if (dst/'NodeBox').exists():check((dst/'NodeBox').read_bytes()==contents['NodeBox'],'请保留本版钥匙串工具')
else:
    check(not job.exists() and not (dst.is_symlink() or job.is_symlink()),'同名服务已存在')
    dst.mkdir(mode=0o755);dst.chmod(0o755)
if job.exists():
    check(safe(job) and job.read_bytes()==(dst/label).read_bytes(),'服务文件归属')
    if cmd('launchctl','print','system/'+service)==0:check(cmd('launchctl','bootout','system/'+service)==0,'原服务繁忙')
if protected:
    for lock in ('daemon','watch','bridge'):
        with open('/private/var/run/minigate-solo.'+lock+'.lock','a') as handle:
            fcntl.flock(handle,fcntl.LOCK_EX)
    check_closed()
private.mkdir(mode=0o700,exist_ok=True)
check(safe(private,True) and private.stat().st_mode&0o077==0,'私有目录')
if not (private/'probe').exists():store(private/'probe',os.urandom(32),0o600)
for d in (dst/'runtime',dst/'runtime/psutil'):
    if not d.exists():d.mkdir();d.chmod(0o700)
    check(safe(d,True),'运行库目录异常')
for name,data in contents.items():
    mode=0o700 if name in ('KeyBox','NodeBox','Relay','location','Inventory') else 0o755 if name in ('WebProbe','Identity') else 0o644
    if not (dst/name).exists() or (dst/name).read_bytes()!=data or not safe(dst/name):store(dst/name,data,mode)
    else:(dst/name).chmod(mode)
for name in ('KeyBox','NodeBox','Relay','location','WebProbe','Identity','Inventory'):
    check(cmd('/usr/bin/codesign','--verify','--strict',dst/name)==0,'本机构建签名 '+name)
store(dst/'manifest.json',manifest,0o644);store(job,contents[label],0o644)
if protected:check_closed()
check(cmd('/bin/launchctl','bootstrap','system',job)==0,'启动单机控制服务')
print('已在保护下更新，即将重新核验' if protected else '单机控制组件已安装，尚未切换网络')

