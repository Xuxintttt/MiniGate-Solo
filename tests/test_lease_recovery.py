"""Run the installed recovery loop with fake clocks, children and network I/O."""
import contextlib,json,runpy,tempfile,unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock
here=Path(__file__).resolve().parent
wifi=runpy.run_path(str(here/'test_wifi_transition.py'))
pol=wifi['pol']

class LeaseRecovery(unittest.TestCase):
    def setUp(self):
        tmp=tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root=Path(tmp.name)
        self.now=100
        self.actions=[]
        self.reason='unreachable'
        self.active=True
        self.guard_ok=True
        self.pin_valid=True
        self.changed=False
        self.failed=False
        self.tries=0
        self.halt=False
        self.pid=230
        self.profile=dict(wifi['machine'](),LanBinding='a'*64,WiFiDHCP=True,Management=False,
                          ManagementPeer='192.168.88.27',PC='192.168.88.1')
        self.target=pol['lan_snapshot'](self.profile,'172.20.10.3','255.255.255.240','172.20.10.1')
        paths={k:root/k for k in 'STATE STOP RECHECK RENEW RECOVERY ACTIVE STATUS ATTEMPT LAN_PIN'.split()}
        paths['STATE'].touch()
        (root/'ready').touch()
        self.clock=SimpleNamespace(monotonic=lambda:self.now,time=lambda:self.now,sleep=self.sleep,
                                  clock_gettime=lambda _:self.now,CLOCK_MONOTONIC=0)
        self.mocks=dict(ROOT=root,RUN=root,PRIVATE=root,SOLO='MiniGateSolo',PY='python',**paths)
        self.mocks.update(location=lambda:'MiniGateSolo',log=lambda x:None,contextlib=contextlib,
            call=self.call,validate=lambda:None,time=self.clock,sp=SimpleNamespace(Popen=self.popen,DEVNULL=None),
            mutex=lambda *args:contextlib.nullcontext(),atomic=self.atomic,
            status=lambda s:None,journal=lambda event,*a,**kw:self.actions.append(event),
            pol=dict(pol,read_snapshot=self.snapshot,binding_mac=lambda *args:self.pin_valid),
            machine=lambda:self.profile,guard=lambda op:self.actions.append(op),stopped=lambda:self.halt,
            watch_stalled=lambda *a:not self.guard_ok,stopchild=lambda p:None,
            record_recovery=lambda *args:None,runpy=SimpleNamespace(run_path=lambda path:{'scan':lambda uid:None}),
            wifi_identity=lambda m:'profile-same',trace_failure=lambda *a:None,report_error=lambda e:self.errors.append(e),
            renew_wifi=self.renew,restore_static=lambda m:self.actions.append('restored_old'))
        self.errors=[]
        self.env=wifi['selected'](here.parent/'mac/solo.py',
            ['Failure','LeaseFault','require','lane','route_ok','auto_lease_key','note_lease_failure',
             'request_renewal','request_auto_lease','commit_lease','run','dial_info','isolate_child'],self.mocks)
    def snapshot(self,path,**kw):
        if path==self.env['ATTEMPT']:
            return dict(At=int(self.now),PID=self.pid,Code=self.reason,TCP=2000,SSH=-1,First=-1,RX=0,TX=0,Pinned=False)
        if path==self.env['RENEW']:return json.loads(path.read_bytes())
        return {}
    def sleep(self,delay):
        self.now+=delay
        if self.now>125:self.halt=True
    def atomic(self,path,data,*a):
        if path==self.env['ROOT']/'machine.json':
            if self.failed:raise OSError('disk full')
            self.profile=data
            self.changed=True
            self.actions.append('committed')
        else:path.write_bytes(data if isinstance(data,bytes) else json.dumps(data).encode())
    def call(self,cmd,*args,**kw):
        if cmd=='/sbin/ifconfig':return 'status: active' if self.active else 'status: inactive'
        if cmd=='networksetup':return 'Router: (null)\nIPv6: Off\nIP address: '+self.profile['Mac']
        if cmd=='ipconfig':return '' if self.reason=='address' and not self.changed else self.profile['Mac']
        if cmd=='route':return 'gateway: '+self.profile['Gateway']+'\ninterface: en3\nHOST'
        if cmd=='/usr/sbin/arp':return 'Neighbor Address Expire(O) Expire(I) Netif Refs\n'
        raise AssertionError(cmd)
    def popen(self,args,**kw):
        if args[-1]=='watch':return SimpleNamespace(pid=222,poll=lambda:None)
        self.pid+=1
        self.actions.append('start_relay')
        if self.changed:self.halt=True
        return SimpleNamespace(pid=self.pid,poll=lambda:1)
    def renew(self,m):
        self.tries+=1
        self.assertTrue(self.env['RENEW'].exists())
        self.assertEqual(self.actions[-1],'dhcp_auto')
        self.assertIn('lock',self.actions)
        if self.reason!='address':
            self.assertEqual(self.actions.count('isolate'),3)
        return self.target
    def test_same_profile_new_subnet(self):
        for reason in ('unreachable','tcp_timeout','address'):
            with self.subTest(reason=reason):
                if reason!='unreachable':self.setUp()
                self.reason=reason
                self.env['run']()
                self.assertEqual(self.errors if reason!='address' else self.errors[1:],[])
                self.assertEqual(self.tries,1)
                self.assertTrue(self.changed)
                self.assertLess(self.actions.index('committed'),self.actions.index('dhcp_ok'))
                self.assertEqual(self.actions[-2:],['start_relay','lock'])
                self.assertNotIn('release',self.actions)
                self.assertNotIn('opened',self.actions)
    def test_no_renewal_if_link_is_down(self):
        self.active=False
        self.env['run']()
        self.assertFalse(self.tries)
    def test_unpaired_or_static_network(self):
        self.profile['WiFiDHCP']=False
        self.assertIsNone(self.env['auto_lease_key'](self.profile,'same'))
        self.profile['WiFiDHCP']=True
        self.pin_valid=False
        self.assertIsNone(self.env['auto_lease_key'](self.profile,'same'))
        self.pin_valid=True
        self.profile.pop('LanBinding')
        self.assertIsNone(self.env['auto_lease_key'](self.profile,'same'))
    def test_recheck_does_not_stick_if_no_address(self):
        self.env['RECHECK'].touch()
        self.reason='address'
        self.env['run']()
        self.assertTrue(self.changed)
        self.assertFalse(self.env['RECHECK'].exists())
    def test_manual_and_guard_precedence(self):
        e=self.env
        watch=SimpleNamespace(pid=102,poll=lambda:None)
        for block in ['RECHECK','RENEW','watch','pause','stop']:
            state=pol['AutoLease']()
            for t in [100,105]:
                self.now=t
                e['note_lease_failure'](state,self.profile,'same','unreachable')
            self.assertTrue(state.pending)
            if block in ['RECHECK','RENEW']:e[block].write_bytes(b'manual')
            if block=='watch':self.guard_ok=False
            if block=='pause':(e['RUN']/'minigate-solo.pause').touch()
            if block=='stop':self.halt=True
            e['request_auto_lease'](state,self.profile,'same',watch,0)
            if block=='RENEW':self.assertEqual(e['RENEW'].read_bytes(),b'manual')
            else:self.assertFalse(e['RENEW'].exists())
            self.assertFalse(state.pending)
            self.guard_ok=True
            self.halt=False
            for path in [e['RENEW'],e['RECHECK'],e['RUN']/'minigate-solo.pause']:path.unlink(missing_ok=True)
    def test_unknown_arp_and_ssh_timeout_do_not_trigger(self):
        self.env['call']=Mock(side_effect=lambda cmd,*a,**k:'status: active' if cmd=='/sbin/ifconfig' else '')
        for reason in ['tcp_timeout','ssh_timeout','auth_denied','tcp_refused']:
            state=pol['AutoLease']()
            for self.now in [100,105,110]:
                self.assertFalse(self.env['note_lease_failure'](state,self.profile,'same',reason))
    def test_config_write_failure_restores_and_cools_down(self):
        self.failed=True
        self.env['run']()
        self.assertFalse(self.changed)
        self.assertEqual(self.tries,1)
        self.assertIn('restored_old',self.actions)
        self.assertIn('dhcp_failed',self.actions)
        self.assertNotIn('dhcp_ok',self.actions)
        self.assertFalse(self.env['RENEW'].exists())

if __name__=='__main__':unittest.main()

