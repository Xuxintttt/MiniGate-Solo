#!/usr/bin/python3 -I
"""Create offline archives from the allowlisted components of a verified build."""
import hashlib,json,sys,stat,re
from pathlib import Path
from zipfile import ZipFile,ZipInfo,ZIP_DEFLATED
src=Path(__file__).resolve().parents[1]
stage=Path(sys.argv[1]).resolve()
vendor=Path(sys.argv[2]).resolve()
target=Path(sys.argv[3]).resolve()
target.mkdir(exist_ok=True,parents=True)
version=re.search(r'^const controllerBuild = "([0-9]+\.[0-9]+\.[0-9]+)"$',(src/'gateway/dns.go').read_text(encoding='utf-8'),re.M)[1]
def digest(data):return hashlib.sha256(data).hexdigest()
def put(z,name,data,mode=0o644):
    if not (name.startswith(('Release/','Source/')) and '..' not in name.split('/') and '\\' not in name):raise ValueError(name)
    if name in z.namelist():raise ValueError(name)
    info=ZipInfo(name,date_time=(2026,12,26,0,0,0))
    info.create_system=3;info.external_attr=(stat.S_IFREG|mode)<<16;info.compress_type=ZIP_DEFLATED
    z.writestr(info,data)
def files(folder):
    for f in sorted(folder.rglob('*')):
        if f.is_file() and not f.is_symlink() and '__pycache__' not in f.parts and f.suffix!='.pyc' and f.name!='.DS_Store':yield f
def release():
    import runpy, tempfile
    dist=runpy.run_path(str(src/'tools/distribute.py'))
    build=stage.parent if stage.name=='Runtime' else stage
    parts,_,_=dist['assemble'](build)
    installer=dist['INSTALL']
    print('arm64 deployment targets',installer['native_checks'](parts,installer['validate'](parts)))
    with tempfile.TemporaryDirectory() as tmp:
        folder=Path(tmp).resolve()/'MiniGateSolo'
        dist['main'](build,folder)
        with ZipFile(target/('MiniGateSolo-'+version+'-Mac-arm64.zip'),'w') as z:
            for f in files(folder):
                put(z,'Release/'+f.relative_to(folder).as_posix(),f.read_bytes(),f.stat().st_mode&0o777)
def source():
    if not (vendor/'modules.txt').is_file():raise ValueError('missing dependencies')
    with ZipFile(target/('MiniGateSolo-'+version+'-Source.zip'),'w') as z:
        for base in ['third_party','gateway','licenses','mac','tests','tools']:
            for f in files(src/base):
                if 'vendor' in f.relative_to(src).parts:continue
                if base=='tools' and f.name not in ('build-actions.sh','build-mac.sh','build-panel.sh','bundle.py',
                    'diagnose.command','distribute.py','first-install.py','first-install.command','install.py',
                    'panel.py','pins.py','test-panel-ui.sh','update-panel.command'):continue
                if f.name in ('machine.json','before.json','windows-lan.json','vnc-discovery.json') or f.suffix in ('.pem','.p12','.key','.log','.dpapi','.xml'):raise ValueError('private file in source')
                put(z,'Source/'+f.relative_to(src).as_posix(),f.read_bytes(),0o755 if f.suffix in ('.command','.sh') else 0o644)
        for f in files(vendor):put(z,'Source/gateway/vendor/'+f.relative_to(vendor).as_posix(),f.read_bytes())
        for f in ('.gitignore','.gitattributes','README.md','PANEL.md','FILE-GUARD.md','LOCATION.md','SERVER.md','THIRD_PARTY.md'):
            put(z,'Source/'+f,(src/f).read_bytes())
release();source()
for f in sorted(target.glob('MiniGateSolo-*.zip')):
    with ZipFile(f) as z:
        assert z.testzip() is None
        assert not any(Path(n).name in {'machine.json','before.json','paired-macos.xml','windows-lan.json','vnc-discovery.json','locator-v1.dpapi','events.log','history.jsonl','controller.v21.dpapi','.env','credentials.json'} for n in z.namelist())
    print(f.name,len(z.filelist),f.stat().st_size,digest(f.read_bytes()))
