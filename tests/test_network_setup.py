"""Offline tests. No networking, real credentials, sudo or Keychain writes."""
import os, sys, runpy, tempfile, unittest, json, pwd, io, contextlib
from unittest.mock import patch
from pathlib import Path
src=Path(__file__).resolve().parents[1]/'mac'
net=runpy.run_path(str(src/'network.py'))
policy=runpy.run_path(str(src/'policy.py'))
sample=dict(Host='1.1.1.1',Exit='9.9.9.9',Country='KR',Zone='Asia/Seoul',
            ServerKey='SHA256:'+'A'*43,ServerUser='demo',Password='simulated only')
class TestProfiles(unittest.TestCase):
    def test_invalid(self):
        for key,val in [('Host','127.0.0.1'),('Exit','10.0.0.1'),('Exit',sample['Host']),
                        ('Zone','../../etc'),('Zone','Local'),('Port','2222'),('Country','CN'),
                        ('Country','ZZ'),('ServerKey','foo'),('Password',''),('ServerUser','-v')]:
            with self.subTest(key=key,val=val):
                with self.assertRaises(net['SetupError']):net['parse'](dict(sample,**{key:val}))
    def test_no_automatic_language_changes(self):
        for p in ['solo.py','guard.py','guest.py']:
            code=(src/p).read_text()
            for token in ['AppleLanguages','AppleLocale','ko-KR','ko_KR','putlangs']:
                self.assertNotIn(token,code)
        self.assertIn('check_timezone(m)',(src/'solo.py').read_text())
        self.assertIn('TMAutomaticTimeZoneEnabled',(src/'guard.py').read_text())
    def setUp(self):
        temp=tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root=Path(temp.name)
        (self.root/'Private').mkdir()
        self.path=self.root/'machine.json'
        self.uid=os.stat('/dev/console').st_uid
        self.items={}
        self.reject=False
        p=patch.dict(net['configure'].__globals__,dict(OWNER=self.root/'owner',time_zone_ready=lambda _:None))
        p.start();self.addCleanup(p.stop)
        (self.root/'owner').write_text(str(self.uid))
    def machine(self):return policy['verify_machine'](json.loads(self.path.read_bytes()))
    def invoke(self,request,approval=None,automatic=False):
        def call(exe,*args,stdin=None):
            if exe=='route':return 'interface: en0'
            if exe=='/usr/bin/ssh-keygen':
                if '-lf' in args:return '256 SHA256:'+'B'*43+' local'
                return ''
            if exe==self.root/'KeyBox':
                self.assertEqual(args,('check',));return ''
            if exe==self.root/'Relay':
                self.assertEqual(args,('--verify',))
                slot=self.machine().get('CredentialSlot')
                if slot:self.assertIn(slot,self.items)
                if self.reject:raise RuntimeError('simulated rejection')
                return ''
            self.assertEqual(exe,self.root/'NodeBox')
            action,slot=args
            if action=='init':
                self.assertNotIn(slot,self.items)
                self.items[slot]=json.loads(stdin)
            elif action=='check':self.assertIn(slot,self.items)
            elif action=='remove':del self.items[slot]
            else:self.fail('unexpected')
        def atomic(p,v,*args):p.write_text(json.dumps(v))
        def snapshot(m):
            return policy['lan_snapshot'](m,'192.168.100.8','255.255.255.0','192.168.100.1')
        with contextlib.redirect_stdout(io.StringIO()):
            net['configure'](request,self.uid,self.root,call,atomic,lambda *a,**k:True,snapshot,self.machine,lambda op:self.assertEqual(op,'check'),approval,automatic)
    def test_first_switch_undo(self):
        self.invoke(sample)
        m=self.machine()
        self.assertFalse(m['Management'])
        self.assertNotIn('LanBinding',m)
        self.assertEqual(m['PC'],m['Gateway'])
        self.assertNotIn('5900',policy['rules'](m,'utun5'))
        self.assertEqual(m['ExitMasked'],'9.9.•••.9')
        self.assertNotIn('Language',m)
        self.invoke(dict(sample,Exit='8.8.4.4',Country='JP',Zone='Asia/Tokyo'))
        self.assertEqual(self.machine()['Country'],'JP')
        self.invoke({'Action':'previous'})
        self.assertEqual(self.machine()['CredentialSlot'],m['CredentialSlot'])
        self.invoke(dict(sample,Exit='8.8.8.8'))
        self.assertEqual(len(self.items),2)
        for f in self.root.rglob('*'):
            if f.is_file():
                for secret in (sample['Password'],sample['ServerKey'],sample['Exit']):
                    self.assertNotIn(secret,f.read_text())
    def test_original_pair(self):
        self.invoke(sample)
        m=self.machine()
        for k in ('CredentialSlot','ExitMasked','Country'):del m[k]
        m.update(LanBinding='f'*64,Language='ko-KR',Region='ko_KR')
        self.path.write_text(json.dumps(m))
        self.invoke(dict(sample,Exit='8.8.8.8'))
        self.invoke({'Action':'previous'})
        self.assertEqual(self.machine()['LanBinding'],m['LanBinding'])
        self.assertNotIn('CredentialSlot',self.machine())
        self.assertNotIn('Language',self.machine())
    def test_rollback(self):
        self.reject=True
        with self.assertRaises(RuntimeError):self.invoke(sample)
        self.assertFalse(self.path.exists())
        self.assertFalse(self.items)
        self.reject=False
        self.invoke(sample)
        before=self.machine()
        self.reject=True
        with self.assertRaises(RuntimeError):self.invoke(dict(sample,Exit='8.8.8.8'))
        self.assertEqual(before,self.machine())
        self.assertEqual(len(self.items),1)
    def test_authorized_intent(self):
        auth=dict(Tx='d'*32,Hash='b'*64)
        self.invoke(sample,auth,True)
        path=self.root/'Private/setup-intent.json'
        permit=json.loads(path.read_text())
        slot=self.machine()['CredentialSlot']
        self.assertEqual(permit['Tx'],auth['Tx'])
        self.assertEqual(permit['Slot'],slot)
        self.assertEqual(self.items[slot]['Enrollment'],auth['Tx'])
        self.assertNotIn('Enrollment',self.machine())
        self.assertNotIn(sample['Password'],path.read_text())
        self.invoke(dict(sample,Exit='8.8.4.4'))
        self.assertFalse(path.exists())
        self.assertNotIn('Enrollment',self.items[self.machine()['CredentialSlot']])
    def test_no_implicit_install(self):
        auth=dict(Tx='d'*32,Hash='b'*64)
        for r,a,w in [(sample,auth,False),(dict(sample,Zone='Asia/Tokyo'),auth,True),
                      (sample,dict(auth,Tx='bad'),True),(dict(sample,Country='JP'),auth,True)]:
            with self.assertRaises(net['SetupError']):self.invoke(r,a,w)
        self.assertFalse(self.items)
        self.assertFalse(self.path.exists())
        self.assertFalse((self.root/'Private/setup-intent.json').exists())
    def test_foreign_owner(self):
        (self.root/'owner').write_text(str(self.uid+1))
        with self.assertRaises(net['SetupError']):self.invoke(sample)
        self.assertFalse(self.items)
if __name__=='__main__':unittest.main()
