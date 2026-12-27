"""Only local synthetic events. No attempts to authenticate or block real users."""
from pathlib import Path
import unittest,json,runpy
w=runpy.run_path(str(Path(__file__).resolve().parents[1]/'gateway/watchdog/watch.py'))
Watch=w['Watch']
key='SHA256:'+'A'*43
def good(ip='192.0.2.41',user='mgsolo',fp=key):
    return f'Accepted publickey for {user} from {ip} port 12001 ssh2: ED25519 {fp}'
def failure(ip='192.0.2.41',name='invalid'):
    return f'Invalid user {name} from {ip} port 32000'
class Filter(unittest.TestCase):
    def setUp(self):
        self.ops=[]
        self.a=Watch({'mgsolo':key,'root':'SHA256:'+'B'*43},lambda ip,flag:self.ops.append((ip,flag)) or True)
    def many(self,addr,at=0,n=8):
        for i in range(n):self.a.feed(failure(addr),i+1,at+i)
    def test_deduplicate_and_threshold(self):
        for i in range(4):
            self.a.feed(failure(),i,i)
            self.a.feed('Failed password for invalid user invalid from 192.0.2.41 port 32000 ssh2',i,i+0.1)
        self.assertFalse(self.ops)
        self.a.feed(failure(),8,10)
        self.assertEqual(self.ops,[('192.0.2.41',True)])
        self.assertEqual(self.a.snapshot(909)['active'],1)
        self.assertEqual(self.a.snapshot(910)['active'],0)
    def test_valid_key_unblocks_shared_nat(self):
        self.many('192.0.2.41')
        self.a.feed(good(),13,80)
        self.many('192.0.2.41',100)
        self.assertEqual(self.ops,[('192.0.2.41',True),('192.0.2.41',False)])
        self.assertEqual(self.a.snapshot(101)['active'],0)
    def test_ip_roaming_and_other_sources(self):
        for i in range(50):
            ip='192.0.2.'+str(i+1)
            self.a.feed(good(ip),i,1)
            self.many(ip,2)
        self.assertFalse(self.ops)
        self.many('2001:db8::1',10)
        self.assertEqual(self.ops,[('2001:db8::1',True)])
    def test_network_noise_never_counts(self):
        for i in range(100):
            for s in ['kex_exchange_identification: Connection closed','Timeout before authentication','Connection reset by 192.0.2.41 port 32000 [preauth]','SSH 通道失去响应','DHCP','banner exchange: invalid format','drop connection #10 from 192.0.2.41 past MaxStartups']:
                self.a.feed(s,i,i)
        self.assertFalse(self.ops);self.assertEqual(self.a.stats['maxstart'],100)
    def test_untrusted_strings_and_old_events(self):
        for i in range(10):
            self.a.feed(failure(),i,i,True)
            self.a.feed(failure(name='hi from 192.0.2.18 port 1111'),1,i)
            self.a.feed(failure('1.1.1.1;'),1,i)
        self.a.feed(good(fp='SHA256:'+'X'*43),11,11)
        self.assertFalse(self.a.good)
        self.assertEqual(self.a.stats['unknown'],1);self.assertFalse(self.ops)
        self.assertNotIn('192.0.',json.dumps(self.a.snapshot(20)))
    def test_stale_counters_and_broken_firewall(self):
        self.many('192.0.2.41',n=4);self.many('192.0.2.41',604,n=4)
        self.assertFalse(self.ops)
        self.a.apply=lambda *a:False
        self.a.feed(failure(),1,613)
        self.assertEqual(self.a.stats['errors'],1)
        self.assertEqual(self.a.snapshot(613)['active'],0)
    def test_preauth_success_not_confused(self):
        self.a.feed('Accepted password for root from 192.0.2.41 port 32123 ssh2',1,34)
        self.assertEqual(self.a.stats['other'],1)
        self.assertFalse(self.a.good)
        self.a.feed(good(user='root',fp='SHA256:'+'B'*43),11,40)
        self.assertEqual(self.a.stats['admin'],1)
if __name__=='__main__':unittest.main()
