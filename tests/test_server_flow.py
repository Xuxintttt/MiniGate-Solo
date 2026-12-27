"""Exercise the real interactive stdin/stdout bridge with a local mock.
No administrator credentials, network access, privilege or host files needed.
"""
import contextlib
import io
import json
import os
from pathlib import Path
import pwd
import runpy
import subprocess as sp
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

root=Path(__file__).resolve().parents[1]
network=runpy.run_path(str(root/'mac/network.py'))
request=dict(Host='9.9.9.9',Exit='8.8.4.4',ServerUser='demo',Password='transient-演示')
pin='SHA256:'+'A'*43
fixture=r'''
import json,sys
msg=json.loads(sys.stdin.buffer.readline())
assert set(msg)=={'Host','Exit','ServerUser','Password','Bind'} and msg['Bind']=='192.168.49.21'
assert msg['Password']=='transient-演示'
def send(**kw):print(json.dumps(kw),flush=True)
mode=sys.argv[-1]
if mode=='order':
    send(Kind='plan')
    sys.exit(1)
key='SHA256:'+'A'*43
send(Kind='fingerprint',Key=key,Algorithm='ssh-ed25519')
if sys.stdin.readline().strip()!='fingerprint-accepted':sys.exit(2)
if mode=='error':
    send(Kind='error',Message='模拟预检拒绝')
    sys.exit(1)
send(Kind='plan',Existing=mode=='existing',Package=False,NIC='ens18')
if sys.stdin.readline().strip()!='plan-accepted':sys.exit(3)
send(Kind='approved',Key=key if mode!='replace' else 'SHA256:'+'B'*43,
     Tx='' if mode=='existing' else '1'*32, Hash='' if mode=='existing' else 'c'*64)
'''


class Delivery(unittest.TestCase):
    def test_four_fields_only(self):
        network['seoul_request'](request)
        for k in ('Country','Zone','ServerKey','Bind','AdminPassword','Port','Enrollment'):
            with self.assertRaises(network['SetupError']):
                network['seoul_request'](dict(request,**{k:'extra'}))
        for k in request:
            with self.assertRaises(network['SetupError']):
                network['seoul_request']({x:y for x,y in request.items() if x!=k})
        for k,v in (('Host','localhost'),('Host','10.0.0.1'),('Exit',request['Host']),
                    ('Password','bad\nline'),('ServerUser','a;id')):
            with self.assertRaises(network['SetupError']):
                network['seoul_request'](dict(request,**{k:v}))

    def simulate(self,mode,answers=('fingerprint-accepted','plan-accepted')):
        uid=os.getuid()
        def stat(path,*args,**kwargs):
            if os.fspath(path)=='/dev/console':
                return type('Console',(),dict(st_uid=uid))
            return real_stat(path,*args,**kwargs)
        real_stat=os.stat
        real_process=sp.Popen
        def mock_run(args,*a,**kw):
            self.assertEqual(args,[self.tmp/'Relay','--review-server'])
            return real_process([sys.executable,'-I','-c',fixture,mode],*a,**kw)
        def stdin(fd,timeout,limit=4096):
            if fd==0:return next(replies).encode()
            return network['read_line'](fd,timeout,limit)
        replies=iter(answers)
        def snapshot(m):
            self.assertEqual(m['Zone'],'Asia/Seoul')
            self.assertEqual(m['Endpoint'],request['Host'])
            return dict(m,Mac='192.168.49.21')
        def machine():return dict(UID=uid,User=pwd.getpwuid(uid).pw_name)
        def call(*args):
            self.assertEqual(args,('networksetup','-getcurrentlocation'))
            return 'Automatic'
        with tempfile.TemporaryDirectory() as directory:
            self.tmp=Path(directory)
            (self.tmp/'machine.json').write_text('{}')
            events=io.StringIO()
            with patch.dict(network['review'].__globals__,dict(read_line=stdin,time_zone_ready=lambda x:None)), \
                 patch.object(os,'stat',stat), patch.object(sp,'Popen',mock_run),contextlib.redirect_stdout(events):
                answer=network['review'](request,uid,self.tmp,call,None,snapshot,machine)
            text=events.getvalue()
            self.assertNotIn(request['Password'],text)
            self.assertNotIn('AdminPassword',text)
            self.assertEqual([json.loads(s)['Kind'] for s in text.splitlines()],['fingerprint','plan'])
            return answer
    def test_review_new(self):
        data,approval=self.simulate('new')
        self.assertEqual(data,dict(request,Country='KR',Zone='Asia/Seoul',ServerKey=pin))
        self.assertEqual(approval,dict(Tx='1'*32,Hash='c'*64))
    def test_review_existing(self):
        _,approval=self.simulate('existing')
        self.assertIsNone(approval)
    def test_unapproved(self):
        for mode in ('order','replace','error'):
            with self.subTest(mode=mode):
                with self.assertRaises(network['SetupError']):self.simulate(mode)
        for answers in (('cancel',),('fingerprint-accepted','cancel'),('plan-accepted',)):
            with self.assertRaises(network['SetupError']):self.simulate('new',answers)
    def test_bounded_pipe(self):
        left,right=os.pipe()
        try:
            with self.assertRaises(network['SetupError']):network['read_line'](left,.01)
            os.write(right,b'x'*120+b'\n')
            with self.assertRaises(network['SetupError']):network['read_line'](left,1,64)
            os.close(right)
            self.assertEqual(network['read_line'](left,1),b'x'*56)
            with self.assertRaises(network['SetupError']):network['read_line'](left,1)
        finally:os.close(left)
    def test_admin_bridge(self):
        controller=r'''
import sys,json
i=json.loads(sys.stdin.buffer.readline())
assert 'AdminPassword' in i
for event in ('fingerprint','plan'):
 print(json.dumps(dict(Kind=event)),flush=True)
 assert sys.stdin.readline().strip()==event+'-accepted'
print('{"Kind":"started"}',flush=True)
'''
        reply=iter((b'fingerprint-accepted',b'plan-accepted'))
        output=[]
        def send(fd,data):
            if fd==1:output.append(json.loads(data))
            else:network['write_pipe'](fd,data)
        def read(fd,timeout,limit=4096):
            if fd==0:return next(reply)
            return network['read_line'](fd,timeout,limit)
        data=bytearray(json.dumps(dict(request,AdminPassword='synthetic'),ensure_ascii=False).encode())
        with sp.Popen([sys.executable,'-I','-c',controller],stdin=sp.PIPE,stdout=sp.PIPE,bufsize=0) as p:
            with patch.dict(network['wizard_io'].__globals__,dict(read_line=read,write_pipe=send,
                    event=lambda kind,**kw:output.append(dict(Kind=kind)))):
                network['wizard_io'](p,data)
        self.assertFalse(any(data))
        self.assertEqual(output,[dict(Kind=k) for k in ('fingerprint','plan','started')])
    def test_source_is_included(self):
        self.assertIn('//go:embed server/policy.py',(root/'gateway/enrollment.go').read_text())
        compile((root/'gateway/server/policy.py').read_bytes(),'embedded','exec')
        for path in ('gateway/server/policy.py','gateway/enrollment.go'):
            text=(root/path).read_text()
            for operation in ('flush ruleset','iptables -F','ssh-keyscan','StrictHostKeyChecking=no',
                              'netplan apply','systemctl restart ssh','sshpass','InsecureIgnoreHostKey'):
                self.assertNotIn(operation,text)

if __name__=='__main__':unittest.main(verbosity=2)
