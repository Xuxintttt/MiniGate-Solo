"""No production Wi-Fi access, privileges or system preferences needed."""
import datetime, json, runpy, unittest
from pathlib import Path
from unittest.mock import patch
mac=Path(__file__).resolve().parents[1]/'mac'
p=runpy.run_path(str(mac/'policy.py'))

class LinkMetrics(unittest.TestCase):
    def sample(self,age=2,tx=5.5,retry=101,signal=-20):
        d=datetime.datetime.fromtimestamp(1700000000-age,datetime.timezone.utc)
        return json.dumps(dict(timestamp=d.strftime('%Y-%m-%d %H:%M:%S.%f%z'),processImagePath='/usr/libexec/airportd',
           eventMessage=f'[corewifi] LQM: rssi={signal}dBm noise=-77dBm txRate={tx}Mbps txFrames=35 txFail=12 txRetrans={retry} rxRate=12.0Mbps network = must-not-retain bssid = 01:23:45:67:89:ab')).encode()
    def test_redacted_median(self):
        raw=b'\n'.join([b'invalid',self.sample(10,2),self.sample(2,8.6,188),self.sample(5),self.sample(5),self.sample(50)])
        v=p['radio_summary'](raw,1700000000)
        self.assertEqual(v,dict(rate=55,receive=120,signal=-20,frames=35,resend=101,failed=12,samples=3,age=2))
        b=p['event_document']([],dict(v,code='radio',at=1700000000,filter='unknown',wifi='unknown'))
        self.assertNotIn(b'must-not-retain',b)
        self.assertNotIn(b'01:23:',b)
    def test_bad_metrics_and_missing_command(self):
        for raw in [b'',None,self.sample(age=15),self.sample(age=-3),self.sample(tx=-3),self.sample(signal=0),
            b'1'*65537,self.sample().replace(b'/airportd',b'/unknown'),self.sample().replace(b'txRetrans=',b'missing=')]:
            self.assertEqual(p['radio_summary'](raw,1700000000),{})
        with patch('subprocess.run',side_effect=OSError('unsupported')):self.assertEqual(p['local_radio'](),{})
    def test_close_after_authenticated_dial(self):
        rec=dict(PID=142,At=1700000000,Code='connected',TCP=212,SSH=12250,First=241,Pinned=True,RX=1300,TX=1200,
                 KeyMS=8000,LimitMS=18000,Link=dict(RTT=224,Retrans=5,Packets=55),
                 Check=dict(Target='ptr',Reason='timeout',Attempts=2,FirstMS=4201,LastMS=4202,Elapsed=8524))
        obs=p['dial_measure'](rec,142,1700000001,False)
        self.assertEqual((obs['target'],obs['issue'],obs['budget'],obs['keyms'],obs['retr']),('ptr','timeout',18000,8000,5))
        self.assertEqual(p['event_reason']('','link',obs),'dns')
        self.assertEqual(p['event_reason']('','link',dict(obs,target='dual')),'exit')
        self.assertEqual(p['event_reason']('','guard',obs),'guard')
        self.assertFalse(p['AutoLease']().observe(('x',),obs['reason'],True,123))
        self.assertFalse(p['dial_measure'](rec,1,1700000001,False))
        self.assertFalse(p['dial_measure'](dict(rec,Pinned=False),142,1700000001,False))
        for field,bad in [('Reason','private message'),('Target','device-id'),('Attempts',4),('Attempts',True),('Elapsed',-1)]:
            self.assertFalse(p['dial_measure'](dict(rec,Check=dict(rec['Check'],**{field:bad})),142,1700000001,False))
    def test_event_envelope(self):
        row=dict(code='dns',target='ns',issue='upstream',tries=1,checkms=227,age=1,at=100,filter='blocked',wifi='up')
        self.assertTrue(p['allowed_event'](row))
        for field,bad in [('target','private'),('issue',[]),('keyms',999999),('rtt',-1),('raw',False),('rate',True)]:
            self.assertFalse(p['allowed_event'](dict(row,**{field:bad})))
        doc=p['event_document']([row]*400,row)
        self.assertLessEqual(len(doc),96*1024)
        self.assertLessEqual(len(json.loads(doc)),300)
    def test_web_attempt_metadata_preserves_failure_and_retries(self):
        import ast,time
        from unittest.mock import Mock
        tree=ast.parse((mac/'guest.py').read_bytes())
        tree.body=[n for n in tree.body if isinstance(n,ast.FunctionDef) and n.name=='web']
        for code,retries in [(-1004,2),(-1202,1),(-1001,1)]:
            cmd=Mock(return_value=(0,json.dumps(dict(result='denied',code=code))))
            env=dict(command=cmd,time=time,guest_retry=p['guest_retry'],base=mac,json=json)
            exec(compile(tree,'guest.py','exec'),env)
            result=env['web']('periodic',True)
            self.assertEqual((result['result'],result['code'],result['tries'],cmd.call_count),('denied',code,retries,retries))
            self.assertNotIn('rtc',result)
            self.assertNotIn('ip',result)

    def test_every_fixed_field_has_display(self):
        s=(mac/'SafetyReview.swift').read_text(encoding='utf-8')
        for name in p['CHECK_TARGETS']|p['CHECK_REASONS']:self.assertIn('"'+name+'"',s)
        self.assertIn('超时',p['failure_hint']('dns','timeout',2))
        self.assertNotIn('取址',p['failure_hint']('auth_denied','',4))
        self.assertIn('热点',p['failure_hint']('tcp_timeout','',4))

if __name__=='__main__':unittest.main(verbosity=2)

