"""Offline fresh-install package tests. No admin rights and no actual system jobs."""
import io
import os
import json
import plistlib
import re
import struct
from pathlib import Path
import runpy
import tempfile
import unittest
from types import SimpleNamespace
from unittest.mock import patch
from zipfile import ZipFile

SOURCE = Path(__file__).resolve().parents[1]
dist = runpy.run_path(str(SOURCE / 'tools/distribute.py'))
app = dist['INSTALL']
sha = app['sha']


def fixture(path):
    def put(name, data):
        out = path / name
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_bytes(data)
    pins = {}
    for name in app['RUNTIME']:
        source = SOURCE / 'mac' / name
        raw = source.read_bytes() if source.is_file() else b'# mock build'
        put('Runtime/' + name, raw)
        pins[name] = sha(raw)
    put('Runtime/manifest.json', json.dumps(pins).encode())
    for name in ('panel.py', 'install.py'):
        put(name, (SOURCE / 'tools' / name).read_bytes())
    for name in ('Disconnect.command', app['PLIST']):
        put(name, (SOURCE / 'mac' / name).read_bytes())
    put('PanelActions', b'F' * 40)
    archive = io.BytesIO()
    with ZipFile(archive, 'w') as z:
        for name in app['PANEL_FILES']:
            raw = (SOURCE / 'mac' / 'Info.plist').read_bytes() if name == 'Info.plist' else b'mock'
            z.writestr(app['APP'].name + '/Contents/' + name, raw)
    put('Panel.zip', archive.getvalue())
    put('Runtime/machine.json', b'not for distribution')
    put('Runtime/Private/history.jsonl', b'personal')
    put('private.key', b'credential')


class Release(unittest.TestCase):
    def test_versions_match(self):
        text=lambda name:(SOURCE/name).read_text(encoding='utf-8')
        info=plistlib.loads((SOURCE/'mac/Info.plist').read_bytes())
        version=info['CFBundleShortVersionString']
        self.assertEqual(info['CFBundleVersion'].split('.')[0],version.replace('.',''))
        self.assertEqual(app['VERSION'],version)
        self.assertIn('const controllerBuild = "'+version+'"',text('gateway/dns.go'))
        allowed=re.search(r'\[("[0-9.]+".*?)\]\.contains\(build\)',text('mac/App.swift'))
        self.assertIsNotNone(allowed)
        self.assertIn(version,json.loads('['+allowed[1]+']'))
        for name in ('README.md','PANEL.md','LOCATION.md','FILE-GUARD.md'):
            self.assertIn('MiniGate Solo '+version,text(name).splitlines()[0])
        self.assertIn('MiniGate Solo '+version,text('tools/diagnose.command'))
        self.assertIn('MiniGate Solo '+version,dist['GUIDE'])

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.base = Path(self.tmp.name).resolve()
        self.stage = self.base / 'build'
        fixture(self.stage)

    def test_bundle(self):
        output = self.base / 'fresh'
        dist['main'](self.stage, output)
        pin = sha((output / 'SHA256SUMS').read_bytes())
        launcher = (output / 'first-install.command').read_text(encoding='utf8')
        self.assertIn(pin, launcher)
        self.assertIn(sha((output / 'first-install.py').read_bytes()), launcher)
        parts = app['read_package'](output, pin)
        self.assertFalse({'Runtime/machine.json', 'Runtime/Private/history.jsonl', 'private.key'} & set(parts))
        self.assertFalse((output / 'Runtime/Private').exists())
        expected={p.relative_to(SOURCE).as_posix():p.read_bytes() for p in (SOURCE/'licenses').rglob('*')
                  if p.name in ('LICENSE','LICENSE.txt','NOTICE')}
        self.assertEqual(len(expected),19)
        self.assertEqual({k:v for k,v in parts.items() if k.startswith('licenses/')},expected)
        self.assertEqual(parts['LOCATION.md'],(SOURCE/'LOCATION.md').read_bytes())
        self.assertRaises(FileExistsError, dist['main'], self.stage, output)
        (output / 'Runtime/NodeBox').write_bytes(b'changed')
        self.assertRaises(ValueError, app['read_package'], output, pin)

    def test_runtime(self):
        path = self.stage / 'Runtime/manifest.json'
        manifest = json.loads(path.read_bytes())
        manifest['machine.json'] = sha((self.stage / 'Runtime/machine.json').read_bytes())
        path.write_bytes(json.dumps(manifest).encode())
        self.assertRaises(ValueError, dist['assemble'], self.stage)

    def test_panel(self):
        with ZipFile(self.stage / 'Panel.zip', 'a') as z:
            z.writestr('../side-effect', 'x')
        self.assertRaises(ValueError, dist['assemble'], self.stage)
        self.assertFalse((self.base / 'side-effect').exists())

    def test_snapshot(self):
        parts, _, _ = dist['assemble'](self.stage)
        work = self.base / 'mock'
        work.mkdir()
        with patch.dict(app['stage'].__globals__, native_checks=lambda parts, panel:None, run=lambda *a: type(
                'MockResult', (), {'stdout': b'CDHash=' + b'a' * 40 + b'\n', 'stderr': b''})()):
            parts['PanelActions'] = b'a' * 40
            app['stage'](parts, work, 507)
        actions = work / app['ACTIONS'].name
        self.assertEqual((actions / 'Owner.uid').read_bytes(), b'507\n')
        self.assertEqual((actions / 'Backup/Update.zip').read_bytes(), parts['Panel.zip'])
        gateway = work / app['HOME'].name
        self.assertFalse((gateway / 'enabled').exists())
        self.assertFalse((gateway / 'machine.json').exists())
        self.assertEqual({x.name for x in (gateway / 'Private').iterdir()}, {'probe'})

    def test_targets(self):
        def native(minimum=14,cpu=0x0100000c,sub=0,platform_id=1):
            return struct.pack('<14I',0xfeedfacf,cpu,sub,2,1,24,0,0,0x32,24,platform_id,minimum<<16,0,0)
        self.assertEqual(app['compatibility'](native(),'panel'),14<<16)
        for raw in (native(27),native(15),native(14,sub=2),native(14,cpu=0x01000007),
                    native(platform_id=2),native()[:-4],b''):
            self.assertRaises(ValueError,app['compatibility'],raw,'panel')

    def test_privacy_preflight(self):
        def fake_output(*argv):
            self.fail('Privacy setup must not require Wi-Fi, a server or Claude')
        env=dict(output=fake_output,run=lambda *a,**kw:SimpleNamespace(returncode=1),
                 os=SimpleNamespace(stat=lambda path:SimpleNamespace(st_uid=507),
                    path=SimpleNamespace(lexists=lambda path:False)))
        for platform,version,ok in [('arm64','14.0',True),('arm64','15.5',True),('arm64','26.5',True),
                                   ('arm64','27.3',True),('arm64','13.6',False),('x86_64','15.0',False)]:
            env['platform']=SimpleNamespace(machine=lambda:platform,mac_ver=lambda:(version,))
            with patch.dict(app['check_machine'].__globals__,env):
                if ok:
                    app['check_machine'](507,network=False)
                    self.assertRaises(ValueError,app['check_machine'],501,network=False)
                else:
                    self.assertRaises(ValueError,app['check_machine'],507,network=False)

    def test_registration_rollback(self):
        # The second job fails. Only the first job and our own files may be removed.
        work = self.base / 'temporary'
        folder = self.base / 'installation'
        work.mkdir()
        folder.mkdir()
        jobs = []
        for name in (app['GATEWAY'], app['PLIST']):
            (work / name).write_bytes(b'new')
        for key in ('APP', 'ACTIONS', 'HOME'):
            (work / app[key].name).mkdir()
        def fake_run(*args, **kwargs):
            if args[1] == 'bootstrap' and args[-1].name == app['PLIST']:
                raise ValueError('mock job rejected')
            if args[1] == 'bootout':
                jobs.append(args[2])
            return type('MockResult', (), {'returncode': 0})()
        moved = []
        def move(src, dst):
            self.assertFalse(dst.exists())
            src.rename(dst)
            moved.append(src.name)
        fake_layout = {key: folder / app[key].name for key in ('APP', 'ACTIONS', 'HOME')}
        fake_layout.update(run=fake_run, move_new=move, JOBS=folder)
        with patch.dict(app['publish'].__globals__, fake_layout):
            self.assertRaisesRegex(ValueError, 'mock job rejected', app['publish'], work, 501)
        self.assertEqual(jobs, ['system/local.minigate.solo'])
        self.assertEqual(list(folder.iterdir()), [])
        self.assertEqual(len(moved), 8)
        self.assertEqual(moved[:4], moved[4:][::-1])

    @unittest.skipUnless(os.uname().sysname == 'Darwin' if hasattr(os, 'uname') else False, 'Darwin only')
    def test_exclusive_rename(self):
        original, target = self.base / 'source', self.base / 'target'
        original.write_bytes(b'a')
        target.write_bytes(b'b')
        self.assertRaises(OSError, app['move_new'], original, target)
        self.assertEqual(target.read_bytes(), b'b')
        target.unlink()
        app['move_new'](original, target)
        self.assertEqual(target.read_bytes(), b'a')

    def test_bad_index(self):
        for name in ('../machine.json', 'licenses/../LICENSE', 'Runtime/Private/probe'):
            manifest = self.stage / 'SHA256SUMS'
            manifest.write_bytes((sha(b'') + '  ' + name + '\n').encode())
            self.assertRaisesRegex(ValueError, '安装清单异常', app['read_package'],
                                   self.stage, sha(manifest.read_bytes()))


if __name__ == '__main__':
    unittest.main()
