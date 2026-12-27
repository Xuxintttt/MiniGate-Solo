#!/usr/bin/python3 -I
"""Install the already-built local app only; never issue a network request."""
from pathlib import Path
import zipfile,sys,os,hashlib,tempfile,stat,plistlib,subprocess as sp,io
os.environ.clear()
os.environ.update(PATH='/usr/bin:/bin:/sbin:/usr/sbin',LC_ALL='C',HOME='/var/root')
os.umask(0o022)
def require(ok,s):
    if not ok:sys.exit(s)
def digest(raw):return hashlib.sha256(raw).hexdigest()
require(len(sys.argv)==3 and os.getuid()==0,'需要管理员授权和构建校验值')
raw=Path(sys.argv[1]).read_bytes()
require(digest(raw)==sys.argv[2],'面板包校验失败')
name='MiniGate Solo.app'
target=Path('/Applications')/name
identifier='local.minigate.solo.panel'
def matches(app):
    return not app.is_symlink() and app.is_dir() and app.lstat().st_uid==0 and plistlib.loads((app/'Contents/Info.plist').read_bytes())['CFBundleIdentifier']==identifier
contents=['Info.plist','MacOS/MiniGate Solo','Resources/AppIcon.icns','_CodeSignature/CodeResources']
with tempfile.TemporaryDirectory(prefix='.minigate-stage-',dir='/Applications') as tmp:
    work=Path(tmp)
    new=work/name
    with zipfile.ZipFile(io.BytesIO(raw)) as z:
        expected={name+'/Contents/'+x for x in contents}
        require({f.filename for f in z.infolist() if not f.is_dir()}==expected,'应用内容不完整')
        for path in expected:
            entry=z.getinfo(path)
            require(entry.file_size<8000000,'应用组件过大')
            p=work/path
            p.parent.mkdir(parents=True,exist_ok=True)
            p.write_bytes(z.read(entry))
            p.chmod(0o755 if '/MacOS/' in path else 0o644)
    require(matches(new),'应用标识异常')
    sp.run(['/usr/bin/codesign','--verify','--deep','--strict',new],check=True)
    old=work/'previous'
    if target.exists() or target.is_symlink():
        require(matches(target),'现有同名应用不属于本安装')
        os.replace(target,old)
    try:
        os.replace(new,target)
        sp.run(['/usr/bin/codesign','--verify','--deep','--strict',target],check=True)
    except BaseException:
        if target.exists() and matches(target):os.replace(target,new)
        if old.exists():os.replace(old,target)
        raise
print('本机面板签名和文件校验通过')
