"""Offline fault injection for the installed Wi-Fi transition, without loading PF."""
import ast,runpy,unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock

here=Path(__file__).resolve().parent
mac=here.parent/'mac'
pol=runpy.run_path(str(mac/'policy.py'))
machine=runpy.run_path(str(here/'test_mac_policy.py'))['machine']

def selected(path,names,env):
    # The entry points require an installed, root-owned job. Execute only the
    # actual functions under test with a closed set of mocked dependencies.
    tree=ast.parse(path.read_bytes())
    tree.body=[node for node in tree.body if isinstance(node,(ast.FunctionDef,ast.ClassDef)) and node.name in names]
    assert {node.name for node in tree.body}==set(names)
    exec(compile(tree,str(path),'exec'),env)
    return env

class Transition(unittest.TestCase):
    def setUp(self):
        self.profile=dict(machine(),PC='192.168.88.1',Management=False,ManagementPeer='192.168.88.27',
                 TrustedLAN='192.168.88.0/24',LanBinding='f'*64,WiFiDHCP=True)
        self.nic=self.profile['Nic']
        self.next='172.20.10.2'
        self.packet='yiaddr = 172.20.10.2\ndhcp_message_type (uint8): ACK 0x5\nsubnet_mask (ip): 255.255.255.240\nrouter (ip_mult): {172.20.10.1}\n'
        self.ops=[]
        self.mode='locked'
        self.net='one'
        self.devices=['one','one']
        self.now=0
        self.fault=''
        clock=SimpleNamespace(monotonic=lambda:self.now,sleep=self.sleep,time=lambda:1,clock_gettime=lambda _:1,CLOCK_MONOTONIC=0)
        fake=dict(pol,read_snapshot=lambda _: [self.mode,'lock-image'],canonical=lambda d,t,s:s=='lock-image' and t==self.mode)
        self.env=selected(mac/'solo.py',['Failure','require','renew_wifi','restore_static'],
            dict(SOLO='MiniGateSolo',ROOT=Path('/mock'),RENEW=SimpleNamespace(exists=lambda:True),ACTIVE='mock',
                 stopped=lambda:False,location=lambda:'MiniGateSolo',status=lambda _:None,call=self.call,guard=self.guard,
                 pol=fake,route_ok=lambda _:True,wifi_identity=lambda _:self.devices.pop(0),
                 time=clock,atomic=Mock()))
    def sleep(self,n):self.now+=n
    def guard(self,op):
        self.ops.append(('guard',op))
        if op=='lease':
            self.assertEqual(self.mode,'')
            self.mode='dhcp'
        elif op=='lock':self.mode=''
        else:self.assertEqual(op,'shutdown')
    def call(self,cmd,*args,**kw):
        self.ops.append((str(cmd),*args))
        if cmd=='pfctl':
            if args[-1]=='show':return ''
            if args[-1]=='-sr':return 'lock-image'
            if args[-1]=='-si':return 'Status: Enabled'
        if cmd=='/usr/sbin/ipconfig':
            self.assertEqual(args,('set',self.nic,'DHCP'))
            self.assertEqual(self.mode,'dhcp')
            return ''
        if cmd=='ipconfig':
            if args[0]=='getpacket':return self.packet
            if args[0]=='getifaddr':return self.next
            if args[0]=='set':
                self.assertEqual(self.mode,'')
                self.assertEqual(args[2],'MANUAL')
                return ''
        if cmd=='networksetup':
            self.assertEqual(args,('-getinfo','MiniGateSolo Wi-Fi'))
            return 'Router: (null)\nIP address: '+self.next+'\nSubnet mask: 255.255.255.240'
        if cmd==Path('/mock/location'):
            self.assertEqual(self.mode,'')
            self.assertIn(args[0],['rebind','activate'])
            if self.fault=='commit' and args[0]=='rebind' and args[2]==self.next:raise RuntimeError('commit failed')
            return ''
        if cmd=='route':
            self.assertEqual(args[:3],('-n','delete','-host'))
            return ''
        self.fail((cmd,args))
    def test_move_subnet(self):
        new=self.env['renew_wifi'](self.profile)
        self.assertEqual((new['Mac'],new['Mask'],new['Gateway']),(self.next,'255.255.255.240','172.20.10.1'))
        self.assertEqual(new['PC'],new['Gateway'])
        self.assertFalse(new['Management'])
        self.assertEqual(new['LanBinding'],self.profile['LanBinding'])
        self.assertEqual(self.mode,'')
        self.assertEqual(self.ops.count(('guard','lease')),1)
    def assert_recovered(self):
        self.assertEqual(self.mode,'')
        self.assertEqual(self.ops.count(('guard','lease')),1)
        self.assertIn(('ipconfig','set',self.nic,'MANUAL',self.profile['Mac'],self.profile['Mask']),self.ops)
        self.assertEqual(self.ops[-1],(str(Path('/mock/location')),'activate'))
    def test_no_offer(self):
        self.packet=''
        with self.assertRaisesRegex(self.env['Failure'],'DHCP'):self.env['renew_wifi'](self.profile)
        self.assertLess(self.now,9)
        self.assert_recovered()
    def test_invalid_offer(self):
        self.packet=self.packet.replace('172.20.10.1','1.1.1.1')
        with self.assertRaises(self.env['Failure']):self.env['renew_wifi'](self.profile)
        self.assert_recovered()
    def test_changed_during_lease(self):
        self.devices[-1]='two'
        with self.assertRaises(self.env['Failure']):self.env['renew_wifi'](self.profile)
        self.assert_recovered()
    def test_commit_failure(self):
        self.fault='commit'
        with self.assertRaises(RuntimeError):self.env['renew_wifi'](self.profile)
        self.assert_recovered()
    def test_wrong_location(self):
        self.env['location']=lambda:'Automatic'
        with self.assertRaises(self.env['Failure']):self.env['renew_wifi'](self.profile)
        self.assertFalse(self.ops)
    def test_expired_acquisition(self):
        state=dict(inProgress=True,stamp=[10,10])
        ctx=selected(mac/'guard.py',['acquiring'],dict(D=self.profile,pol=dict(read_snapshot=lambda *a,**k:state),
            RENEW='x',paused=lambda:False,fresh=lambda rec,age:age==12 and rec['stamp']==[10,10]))
        self.assertTrue(ctx['acquiring']())
        state['stamp']=[1,1]
        self.assertFalse(ctx['acquiring']())
        state.update(stamp=[10,10],inProgress=False)
        self.assertFalse(ctx['acquiring']())
        state['inProgress']=True
        ctx['paused']=lambda:True
        self.assertFalse(ctx['acquiring']())
    def test_dynamic_revoke_and_replace(self):
        saved={'mac':self.profile['Mac'],'peer':'192.168.88.30','time':0}
        table=['192.168.88.30']
        def apply(*args,stdin):
            self.assertEqual(args[-4:],('-T','replace','-f','-'))
            table[:]=stdin.split()
        ctx=selected(mac/'guard.py',['lan_verify'],dict(D=self.profile,LOCAL=self.profile['Mac'],LAN='x',
            pol=dict(read_snapshot=lambda *a,**k:saved),lan_store=lambda ip:saved.update(peer=ip),
            lan_peer=lambda:'192.168.88.69',lan_readback=lambda ip:pol['lan_table_ok'](self.profile,ip,' '.join(table)),
            cmd=apply,PF='pfctl',ANCHOR='mock',TABLE=pol['LAN_TABLE']))
        self.assertTrue(ctx['lan_verify'](True))
        self.assertEqual(table,['192.168.88.69'])
        ctx['lan_peer']=lambda:''
        self.assertTrue(ctx['lan_verify'](True))
        self.assertEqual(table,[])
        table[:]=['192.168.88.0/24']
        self.assertFalse(ctx['lan_verify'](True))

if __name__=='__main__':unittest.main(verbosity=2)
