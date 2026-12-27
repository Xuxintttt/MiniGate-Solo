"""Offline policy tests. They neither load PF nor change network preferences."""
import os, runpy, unittest, struct, json, tempfile, time
from pathlib import Path
HERE=Path(__file__).resolve().parent
path=HERE/'mac'/'policy.py'
if not path.exists():path=HERE.parent/'mac'/'policy.py'
P=runpy.run_path(str(path))
def machine():
    return dict(Endpoint='8.8.4.4',Gateway='192.168.88.1',Management=True,Version='2.1.0',ID='1'*32,User='sample',UID=502,Key='SHA256:'+'A'*43,Nic='en3',PC='192.168.88.27',Mac='192.168.88.35',Mask='255.255.255.0',Language='ja-JP',Region='ja_JP',SystemLang='ja-JP',SystemRegion='ja_JP',WebLang='ja-JP',Zone='Asia/Tokyo',Original='Automatic')
def kernel():
    denies=[f'block return out quick on lo0 proto {s} from any to any port = {p} label "mg_local"' for s in ('tcp','udp') for p in (53,853,7890,9090,9097,19090)]
    return '\n'.join(denies+['pass quick on lo0 all no state',
        'pass out quick on en3 inet proto tcp from 192.168.88.35 to 8.8.4.4 port = 22 user = 0 no state',
        'pass in quick on en3 inet proto tcp from 8.8.4.4 port = 22 to 192.168.88.35 flags A/A no state',
        'pass in quick on en3 inet proto tcp from 192.168.88.27 to 192.168.88.35 port = 22 no state',
        'pass out quick on en3 inet proto tcp from 192.168.88.35 port = 22 to 192.168.88.27 flags A/A no state',
        'block drop out quick on en3 inet proto tcp from 192.168.88.35 to 192.168.88.27 port = 445 label "mg_lan"',
        'pass out quick on utun6 inet from 198.19.77.2 to any no state',
        'pass in quick on utun6 inet from any to 198.19.77.2 no state',
        'block drop quick all'])+'\n'

class LocalPolicy(unittest.TestCase):
    @unittest.skipUnless(hasattr(os,'O_NOFOLLOW') and hasattr(os,'getuid'),'POSIX descriptor checks')
    def test_atomic_state(self):
        from unittest.mock import patch
        with tempfile.TemporaryDirectory() as td:
            p=Path(td)/'active';uid=os.getuid();p.write_text('["utun5","rules"]');p.chmod(0o600)
            read=P['read_snapshot']
            st=p.stat()
            gone=os.stat_result(tuple(st)[:3]+(0,)+tuple(st)[4:])
            real=os.fstat
            n=0
            def transient(fd):
                nonlocal n
                n+=1
                return gone if n<=3 else real(fd)
            with patch.object(os,"fstat",side_effect=transient):
                self.assertEqual(read(p,uid),['utun5','rules'])
            with patch.object(os,"fstat",return_value=gone) as mock:
                self.assertEqual(read(p,uid),{})
                self.assertEqual(mock.call_count,6)
            p.chmod(0o644);self.assertFalse(read(p,uid));self.assertEqual(read(p,uid,private=False),['utun5','rules'])
            p.chmod(0o666);self.assertFalse(read(p,uid,private=False))
            p.chmod(0o600);self.assertFalse(read(p,uid,limit=2))
            p.write_text('{');self.assertFalse(read(p,uid))
    @unittest.skipUnless(hasattr(os,'O_NOFOLLOW') and hasattr(os,'getuid'),'POSIX descriptor checks')
    def test_guard_heartbeat_file(self):
        with tempfile.TemporaryDirectory() as td:
            p=Path(td)/'guard';uid=os.getuid()
            good=dict(stamp=[time.time(),time.clock_gettime(time.CLOCK_MONOTONIC)],pid=os.getpid())
            p.write_text(json.dumps(good));p.chmod(0o600)
            self.assertEqual(P['guard_health'](p,uid),good)
            self.assertFalse(P['guard_health'](p,uid+1))
            link=p.with_suffix('.link');link.symlink_to(p)
            self.assertFalse(P['guard_health'](link,uid))
            hard=p.with_suffix('.hard');os.link(p,hard)
            self.assertFalse(P['guard_health'](p,uid));hard.unlink()
            p.chmod(0o644);self.assertFalse(P['guard_health'](p,uid));p.chmod(0o600)
            for data in (None,{},'x'*600,dict(good,pid=True),dict(good,stamp=[1]),dict(good,stamp=[0,'x'])):
                p.write_text(json.dumps(data));self.assertFalse(P['guard_health'](p,uid))
            p.write_text(json.dumps(dict(good,stamp=[v-5 for v in good['stamp']])))
            self.assertFalse(P['continuous'](*P['guard_health'](p,uid)['stamp'],4.5))
    def test_reconnect_backoff(self):
        wait=P['retry_delay']
        self.assertEqual([wait('出口 SSH 已中断 · 已阻断直连',i) for i in range(5)],[.4,1.2,2.4,5,5])
        for msg in (None,'出口 · SSH 身份验证被拒绝','公钥错误','出口不一致','规则不匹配','本机心跳时钟不连续'):
            self.assertEqual(wait(msg,0),5)
    def test_guest_retry(self):
        retry=P['guest_retry']
        for kind,value in [('term',(7,'000')),('web',{'result':'denied','code':-1004})]:
            self.assertTrue(retry('periodic',1,kind,value))
            self.assertFalse(retry('initial',5,kind,value))
            self.assertFalse(retry('fault',1,kind,value))
        for val in ((22,'500'),(60,'000'),(28,'200'),(0,'1.1.1.1200'),(56,'partial000')):
            self.assertFalse(retry('periodic',1,'term',val))
        for val in ({'result':'denied','code':-1202},{'result':'ok','code':-1004},{'result':'denied','code':-1004,'ip':'1.1.1.1'}):
            self.assertFalse(retry('periodic',1,'web',val))
    def test_machine(self):
        d=P['verify_machine'](machine())
        for delta in [dict(Mac=d['PC']),dict(PC='192.168.10.1'),dict(Endpoint='192.168.88.2'),dict(Gateway='1.2.3.4'),dict(Management=1),dict(PC='192.168.88.0'),dict(PC='192.168.88.255'),dict(Mac='169.254.2.1',PC='169.254.2.2'),dict(UID=0),dict(Key='new'),dict(Nic='en3 foo'),dict(Zone='/foo/../../var'),dict(Original='MiniGate'),dict(Mask='255.0.0.0'),dict(Mask='0.0.0.255'),dict(User='bad\nname')]:
            with self.subTest(delta=delta), self.assertRaises(ValueError):P['verify_machine']({**d,**delta})
    def test_switch_subnet(self):
        d={**machine(),'Gateway':'10.44.10.1','Mac':'10.44.10.12','PC':'10.44.10.16','Mask':'255.255.254.0','Nic':'en0'}
        rules=P['rules'](P['verify_machine'](d))
        self.assertTrue('10.44.10.16' in rules and '10.44.10.12' in rules and 'on en0' in rules)
        self.assertNotIn('192.168.',rules)
        self.assertNotIn('utun',rules)
        self.assertTrue(rules.endswith('block drop quick all\n'))
        with self.assertRaises(ValueError):P['rules'](d,'utun1\npass all')
    def test_exact_rules_order(self):
        k=kernel()
        self.assertTrue(P['canonical'](machine(),'utun6',k))
        for raw in [k+'pass all\n',k.replace('445','444'),k.replace('flags A/A',''),k.replace('en3','en0'),k.replace('utun6','en3'),k.replace('block drop quick all','pass all'),'pass quick on lo0 all no state\n'+k.replace('pass quick on lo0 all no state\n','')]:
            self.assertFalse(P['canonical'](machine(),'utun6',raw))
    def test_parallel_pf(self):
        opt=['scrub-anchor "com.apple/*" all fragment reassemble\nanchor "com.apple/*" all',
            'anchor "com.apple/*" all {\n anchor "000.MiniGateSolo" all {\n'+kernel()+'}\n}\n',
            'nat-anchor "com.apple/*" all\nrdr-anchor "com.apple/*" all',kernel(),'Status: Enabled\n current entries    0','11 example 3456','3456']
        self.assertTrue(P['layout'](*opt))
        for i,append in [(0,'\npass all'),(1,'\npass all'),(1,'\nanchor "child" all {\npass out\n}'),(1,'\nanchor "other" all'),(2,'\nrdr on en2')]:
            q=opt.copy();q[i]+=append;self.assertFalse(P['layout'](*q))
        for i,v in [(4,'Status: Disabled\n current entries    0'),(4,'Status: Enabled\n current entries   3'),(5,'11 other 9876'),(6,'')]:
            q=opt.copy();q[i]=v;self.assertFalse(P['layout'](*q))
    def test_interfaces(self):
        txt='lo0: flags=20<UP,OTHER>\n inet 127.0.0.1\n inet6 ::1\nutun6: flags=1<UP>\n inet 198.19.77.2\nen3: flags=1<UP>\n inet 192.168.88.35\n inet6 fe80::1%en3'
        self.assertEqual(P['interfaces'](txt,'utun6',machine()),(True,True))
        self.assertEqual(P['interfaces'](txt+'\nen7: flags=1<UP>\n inet 10.0.2.11','utun6',machine()),(False,True))
        self.assertEqual(P['interfaces'](txt+'\n inet6 2001:db8::7','utun6',machine()),(True,False))
    def test_more_specific_routes(self):
        t='8.8.4.4 192.168.88.1 UGHS en3\ndefault 198.19.77.1 UG utun6\n0/1 link#8 US utun6\n128.0/1 link#8 US utun6\n192.168.88 link#5 U en3\n'
        self.assertTrue(P['route_table'](t,'utun6',machine()))
        for q in [t.replace('8.8.4.4','8.8.4.5'),t.replace('192.168.88.1 ','192.168.88.2 '),t.replace('UGHS','UG'),t.replace("default 198.19.77.1 UG utun6",""),t+'8.8.8.8 192.168.88.1 UG en3\n',t+'default 192.168.88.1 UG en3\n',t+'1.1.1.1 link#1 US utun5\n',t.replace('U en3','UG en3')]:
            self.assertFalse(P['route_table'](q,'utun6',machine()))
    def test_socket_notice(self):
        def event(k,f=0):return struct.pack('=HBBII',12,5,k,0,f)
        self.assertTrue(all(P['relevant'](event(k)) for k in (1,2,3,12,13,14,18)))
        self.assertFalse(P['relevant'](event(1,0x400)))
        self.assertTrue(P['relevant'](b'?'))
    def test_heartbeat(self):
        now=int(time.time());h=dict(version='2.1.0',beat=True,open=True,time=now,until=now+55,checks={k:'probe' for k in 'egress_policy proxy_transport dns_transport guest_settings browser_settings filesystem_boundary management_boundary fail_closed udp_policy ipv6_policy exit_consistency'.split()})
        self.assertTrue(P['valid_heartbeat'](h,now))
        for x in [dict(version='2.0.0'),dict(beat=False),dict(time=now-9),dict(until=now-1),dict(until=now+60),dict(checks={}),dict(open='true')]:
            self.assertFalse(P['valid_heartbeat']({**h,**x},now))
        wrong=dict(h['checks'])
        wrong['additional']=wrong.pop('exit_consistency')
        self.assertFalse(P['valid_heartbeat']({**h,'checks':wrong},now))
        self.assertFalse(P['valid_heartbeat']({**h,'checks':{**h['checks'],'fail_closed':''}},now))
        self.assertTrue(P['valid_heartbeat'](dict(version='2.1.0',open=False,beat=True,time=now),now))
    def test_isolated_control_stream(self):
        a={'beat':True,'open':False,'time':int(time.time())};b={'request':'0'*32}
        def frame(v):
            raw=json.dumps(v).encode();return struct.pack('!H',len(raw))+raw
        stream=frame(a)+frame(b)
        for i in range(1,len(stream)):
            pending,m=P['controls'](b'',stream[:i])
            tail,n=P['controls'](pending,stream[i:])
            self.assertEqual((tail,m+n),(b'',[a,b]))
        for payload in (b'\x00\x00',b'\xff\xff',b'\x00\x02[]',frame(123)):
            with self.assertRaises(ValueError):P['controls'](b'',payload)
    def test_process_health(self):
        good=dict(pid=2345,utc=1200.7)
        self.assertTrue(P['process_alive'](good,2345,1201))
        for beat in [None,{},[],dict(pid=2345),{**good,'utc':True},{**good,'utc':float('nan')},
                     {**good,'utc':1189},{**good,'utc':1202},{**good,'pid':2346},{**good,'pid':'2345'}]:
            self.assertFalse(P['process_alive'](beat,2345,1201))
    def test_no_remote_management_on_unpaired_subnet(self):
        other={**machine(),'Management':False,'PC':'192.168.88.1'}
        lines=P['rules'](other).splitlines()
        permits=[r for r in lines if r.startswith('pass ') and 'on lo0 ' not in r]
        self.assertEqual(len(permits),2)
        self.assertTrue(all('8.8.4.4' in r and 'port 22' in r for r in permits))
        self.assertIn('user = 0',permits[0])
        self.assertEqual(lines[-1],'block drop quick all')
    def test_firewall_hits(self):
        v=P['pfhits']('mg_lan 35 4 198 0 0 4 198\nmg_local 800 2 0\nmg_local 7 5 0\nbad 800 99 8\n')
        self.assertEqual(v,{'mg_lan':4,'mg_local':7})
    @unittest.skipUnless(hasattr(time,'CLOCK_MONOTONIC'),'POSIX clock required')
    def test_dual_clock(self):
        a=time.time();b=time.clock_gettime(time.CLOCK_MONOTONIC)
        self.assertTrue(P['continuous'](a,b,8))
        for x,y in [(a-4,b),(a,b-4),(a+3,b),(a-9,b-9)]:self.assertFalse(P['continuous'](x,y,8))
class PairedWifi(unittest.TestCase):
    def setUp(self):
        self.adapter='3c:0e:15:06:9d:93'
        self.pin=dict(adapter=self.adapter,pair=machine()['ID'],salt='d'*32)
        self.profile=dict(machine(),ManagementPeer='192.168.88.27',TrustedLAN='192.168.88.0/24',
                          LanBinding=P['digest'](self.pin),PC='192.168.88.1',Management=False)
        self.ip='192.168.88.52'
        self.row=self.ip+' 3c:e:15:6:9d:93 2m42s 1m20s en3 1'
    def peer(self,listing):
        return P['neighbor'](self.profile,self.adapter,listing)
    def test_unicast_hardware_only(self):
        self.assertEqual(P['hardware']('3C:E:15:6:9D:93'),self.adapter)
        for value in (None,123,{},'','00:00:00:00:00:00','ff:ff:ff:ff:ff:ff','03:aa:bb:00:00:00',
                      '3c:e:15:6:9d:93:','3c:0e:15:06:09d:93','3ce.15.6.9d.93','3c:0e:15:06:9d:93\npass all'):
            self.assertFalse(P['hardware'](value))
    def test_local_pair_commitment(self):
        self.assertEqual(P['binding_mac'](self.profile,self.pin),self.adapter)
        for pin in [{},[],None,dict(self.pin,other='1'),dict(self.pin,adapter='00:11:22:33:44:55'),
                    dict(self.pin,pair='c'*32),dict(self.pin,salt='b'*32)]:
            self.assertFalse(P['binding_mac'](self.profile,pin))
        for change in [dict(LanBinding=''),dict(LanBinding='f'*65),dict(Management=True),dict(PC=self.ip)]:
            with self.assertRaises(ValueError):P['verify_machine'](dict(self.profile,**change))
    def test_single_current_arp_entry(self):
        self.assertEqual(self.peer('Neighbor Address Expire(O) Expire(I) Netif\n'+self.row),self.ip)
        for old,new in [('en3','en30'),('2m42s','expired'),('2m42s','permanent'),('2m42s','0s'),
                        ('1m20s','(incomplete)'),('3c:e','3c:f'),('3c:e','ff:e')]:
            self.assertFalse(self.peer(self.row.replace(old,new)))
        for ip in ('192.168.88.0','192.168.88.255','192.168.88.35','192.168.88.1','192.168.89.52',
                   '10.0.0.7','127.0.0.1','0.0.0.0','8.8.8.8','224.1.2.3','::1','192.168.88.52/24','192.168.88.052'):
            self.assertFalse(self.peer(self.row.replace(self.ip,ip)))
        self.assertFalse(self.peer(''))
        self.assertFalse(self.peer('x'*1048577+'\n'+self.row))
    def test_ambiguous_neighbor_and_reassignment(self):
        moved=self.row.replace(self.ip,'192.168.88.151')
        other=self.row.replace('3c:e','3c:0')
        self.assertFalse(self.peer(self.row+'\n'+moved))
        self.assertFalse(self.peer(self.row+'\n'+other))
        self.assertFalse(self.peer(other))
        self.assertEqual(self.peer(other+'\n'+moved),'192.168.88.151')
        self.assertEqual(self.peer(self.row.replace('2m42s','expired')+'\n'+moved),'192.168.88.151')
    def test_only_two_inbound_services(self):
        for tun in ('','utun6'):
            new=P['rules'](self.profile,tun)
            normal=P['rules'](dict(machine(),Management=False,PC='192.168.88.1'),tun)
            additions=[x for x in new.splitlines() if '<mgs_win37>' in x]
            self.assertEqual(len(additions),4)
            self.assertEqual([x for x in new.splitlines() if x not in additions],normal.splitlines())
            for port in (22,5900):
                self.assertIn('pass in quick on en3 inet proto tcp from <mgs_win37> port 1024:65535 to 192.168.88.35 port %d flags any no state'%port,additions)
                self.assertIn('pass out quick on en3 inet proto tcp from 192.168.88.35 port %d to <mgs_win37> port 1024:65535 flags A/A no state'%port,additions)
            self.assertNotIn('192.168.88.27',new)
            self.assertTrue(new.endswith('block drop quick all\n'))
    def test_canonical_readback(self):
        lines=kernel().splitlines()
        lines=[l for l in lines if not ('192.168.88.27' in l and 'port = 22' in l)]
        lines=[l.replace('192.168.88.27','192.168.88.1') for l in lines]
        permits=[]
        for port in (22,5900):
            permits+=['pass in quick on en3 inet proto tcp from <mgs_win37> port 1024:65535 to 192.168.88.35 port = %d no state'%port,
                      'pass out quick on en3 inet proto tcp from 192.168.88.35 port = %d to <mgs_win37> port 1024:65535 flags A/A no state'%port]
        raw='\n'.join(lines[:-1]+permits+lines[-1:])+'\n'
        self.assertTrue(P['canonical'](self.profile,'utun6',raw))
        for before,after in [('<mgs_win37>','any'),('<mgs_win37>','192.168.88.0/24'),('port = 5900','port = 445'),
                             ('1024:65535','1:65535'),('flags A/A','flags any'),('user = 0',''),('block drop quick all','pass all')]:
            self.assertFalse(P['canonical'](self.profile,'utun6',raw.replace(before,after)))
    def test_dynamic_pf_table(self):
        table=P['lan_table_ok']
        self.assertTrue(table(self.profile,self.ip,'  '+self.ip+'\n'))
        self.assertTrue(table(self.profile,'',''))
        self.assertFalse(table(self.profile,'',self.ip))
        for raw in ('',self.ip+'/24',self.ip+'\n'+self.ip,self.ip+'\n10.0.0.44','!'+self.ip,'0.0.0.0/0','192.168.88.1'):
            self.assertFalse(table(self.profile,self.ip,raw))
        self.assertEqual(P['lan_definition'](self.profile,''),'table <mgs_win37> {  }\n')
        for ip in ('10.0.0.2',self.ip+'/32','192.168.88.0','192.168.88.255','192.168.88.1',self.ip+' }\npass all\n'):
            with self.assertRaises(ValueError):P['lan_definition'](self.profile,ip)
        with self.assertRaises(ValueError):P['lan_definition'](machine(),self.ip)
    def test_discovery_enrollment(self):
        record={'binding':self.profile['LanBinding'],'key':'12'*32}
        key=P['discovery_key']
        self.assertEqual(key(self.profile,self.pin,record),bytes.fromhex('12'*32))
        self.assertFalse(key(self.profile,dict(self.pin,salt='5'*32),record))
        for r in [None,{},dict(record,binding='9'*64),dict(record,other=1),
                  dict(record,key='0'*64),dict(record,key='1'*63),dict(record,key=[])]:
            self.assertFalse(key(self.profile,self.pin,r))
    def test_discovery_rules(self):
        ready=dict(self.profile,WiFiDHCP=True,_vnc_discovery=True)
        for mode in ['','dhcp']:
            self.assertEqual(P['rules'](ready,mode),P['rules'](dict(ready,_vnc_discovery=False),mode))
        rules=P['rules'](ready,'utun6')
        self.assertEqual([r for r in rules.splitlines() if '42109' in r],
          ['pass in quick on en3 inet proto udp from 192.168.88.0/24 port 42108 to 192.168.88.255 port 42109 user = 0 no state',
           'pass out quick on en3 inet proto udp from 192.168.88.35 port 42109 to 192.168.88.0/24 port 42108 user = 0 no state'])
        self.assertEqual(''.join(r for r in rules.splitlines(True) if '42109' not in r),P['rules'](self.profile,'utun6'))
        next_wifi=P['lan_snapshot'](ready,'172.20.10.2','255.255.255.240','172.20.10.1')
        after=P['rules'](next_wifi,'utun7')
        self.assertIn('from 172.20.10.0/28 port 42108 to 172.20.10.15 port 42109',after)
        self.assertNotIn('192.168.88.',after)
    def test_discovery_readback(self):
        import re
        d=dict(self.profile,_vnc_discovery=True)
        tail=[re.sub(r' port (22|445|5900|42108|42109)\b',r' port = \1',s.replace(' flags any',''))
              for s in P['rules'](d,'utun6').splitlines()[2:]]
        raw=kernel().split('pass out quick on en3')[0]+'\n'.join(tail)+'\n'
        self.assertTrue(P['canonical'](d,'utun6',raw))
        self.assertFalse(P['canonical'](self.profile,'utun6',raw))
        for old,new in [('42109','5353'),('42108','22'),('192.168.88.0/24','any'),
                        ('192.168.88.255','any'),('42109 user = 0','42109')]:
            self.assertFalse(P['canonical'](d,'utun6',raw.replace(old,new)))
    def test_discovery_authentication(self):
        import socket,struct,hmac
        key=bytes(range(32));now=1700000000;seen={}
        header=struct.pack('!Q',now)+bytes(range(24))
        def msg(ip=self.ip,broadcast='192.168.88.255',k=key):
            return header+hmac.digest(k,b'VNC++/1/ask\0'+header+socket.inet_aton(ip)+socket.inet_aton(broadcast),'sha256')
        def receive(data,ip=self.ip,port=42108,t=now,profile=self.profile):
            return P['discovery_reply'](profile,key,ip,port,data,t,seen)
        q=msg()
        for invalid in (b'',q+b'\0',q[:-1],q[:-1]+bytes([q[-1]^1]),msg(k=b'wrong'),
                        msg(ip='192.168.88.53'),msg(broadcast='192.168.88.127')):
            self.assertFalse(receive(invalid))
        for src in ('192.168.88.1','192.168.88.35','192.168.88.0','192.168.88.255','10.0.0.1','8.8.8.8'):
            self.assertFalse(receive(msg(ip=src),ip=src))
        for delta in (-91,91):self.assertFalse(receive(q,t=now+delta))
        self.assertFalse(receive(q,port=42109))
        self.assertFalse(seen)
        reply=receive(q)
        self.assertEqual(reply,header+hmac.digest(key,b'VNC++/1/reply\0'+header+socket.inet_aton(self.ip)+socket.inet_aton('192.168.88.35'),'sha256'))
        self.assertFalse(receive(q))
        seen.clear()
        self.assertFalse(receive(reply))
        nxt=P['lan_snapshot'](self.profile,'172.20.10.2','255.255.255.240','172.20.10.1')
        self.assertFalse(receive(q,profile=nxt))
        self.assertTrue(receive(msg('172.20.10.3','172.20.10.15'),ip='172.20.10.3',profile=nxt))
    def test_roam_without_legacy_fallback(self):
        for mac,peer,gateway,mask in [('10.42.96.82','10.42.96.110','10.42.96.52','255.255.255.0'),
                ('172.20.10.2','172.20.10.5','172.20.10.1','255.255.255.240'),
                ('192.168.88.35','192.168.88.115','192.168.88.1','255.255.255.0'),
                ('10.5.8.221','10.5.9.3','10.5.8.1','255.255.254.0')]:
            d=P['lan_snapshot'](self.profile,mac,mask,gateway)
            self.assertFalse(d['Management'])
            self.assertEqual(d['PC'],gateway)
            self.assertEqual(P['neighbor'](d,self.adapter,self.row.replace(self.ip,peer)),peer)
            self.assertEqual(P['binding_mac'](d,self.pin),self.adapter)
            self.assertNotIn('192.168.88.27',P['rules'](d))
    def test_dhcp_lease_only(self):
        sample='yiaddr = 10.42.96.82\ndhcp_message_type (uint8): ACK 0x5\nsubnet_mask (ip): 255.255.255.0\nrouter (ip_mult): {10.42.96.52}\ndomain_name_server (ip_mult): {1.1.1.1}\n'
        m=P['dhcp_snapshot'](self.profile,sample,'10.42.96.82')
        self.assertEqual(m,P['lan_snapshot'](self.profile,'10.42.96.82','255.255.255.0','10.42.96.52'))
        for invalid in (sample+sample,sample.replace('ACK','NAK'),sample.replace('10.42.96.52','10.42.96.52, 10.42.96.53'),
                sample.replace('10.42.96.52','10.42.96.82'),sample.replace('10.42.96.52','10.42.98.2'),
                sample.replace('255.255.255.0','0.0.0.0'),sample.replace('10.42.96','8.8.8'),sample.replace('10.42.96.82','10.42.96.83')):
            with self.assertRaises(ValueError):P['dhcp_snapshot'](self.profile,invalid,'10.42.96.82')
    def test_exclusive_temporary_dhcp(self):
        ready=dict(self.profile,WiFiDHCP=True)
        for d in (self.profile,dict(ready,WiFiDHCP=1),machine()):
            with self.assertRaises(ValueError):P['rules'](d,'dhcp')
        normal=P['rules'](ready,'utun6')
        closed=P['rules'](ready)
        for text in (normal,closed):
            self.assertFalse(any('proto udp' in row for row in text.splitlines() if row.startswith('pass ')))
        dhcp=P['rules'](ready,'dhcp')
        self.assertNotIn('<mgs_win37>',dhcp)
        self.assertNotIn('8.8.4.4',dhcp)
        self.assertNotIn('utun',dhcp)
        self.assertTrue(dhcp.endswith('block drop quick all\n'))
        incoming=[r for r in dhcp.splitlines() if r.startswith('pass in ')]
        outgoing=[r for r in dhcp.splitlines() if r.startswith('pass out ')]
        self.assertEqual(outgoing,['pass out quick on en3 inet proto udp from 0.0.0.0 port 68 to 255.255.255.255 port 67 user = 0 no state'])
        self.assertEqual(len(incoming),6)
        for row in incoming:
            self.assertIn('inet proto udp',row)
            self.assertIn('port 67 to',row)
            self.assertTrue(row.endswith('port 68 user = 0 no state'))
        raw=kernel().split('pass out quick on en3')[0]+'\n'.join(x.replace(' port 6',' port = 6') for x in dhcp.splitlines()[2:])+'\n'
        self.assertTrue(P['canonical'](ready,'dhcp',raw))
        self.assertFalse(P['canonical'](ready,'',raw))
        self.assertFalse(P['canonical'](ready,'utun6',raw))
        self.assertFalse(P['canonical'](ready,'dhcp',raw.replace('user = 0','')))
if __name__=='__main__':unittest.main(verbosity=2)
