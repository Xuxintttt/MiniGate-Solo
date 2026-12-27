"""Local policy and QA checks only. No network changes or real browser access."""
import ast,json,runpy,subprocess,sys,unittest
from pathlib import Path
from unittest.mock import Mock
root=Path(__file__).resolve().parents[1]
P=runpy.run_path(str(root/'mac/policy.py'))
keys='egress_policy proxy_transport dns_transport guest_settings browser_settings filesystem_boundary management_boundary fail_closed udp_policy ipv6_policy exit_consistency'.split()
def sample(**fields):
    return dict(dict(version='2.1.0',relayPID=72,instance='1'*19,beat=True,time=100,open=True,until=148,
                checks={k:'ok' for k in keys}),**fields)

class Monitor(unittest.TestCase):
    def test_closed_never_restores(self):
        monitor=P['RecoveryState']()
        for kwargs in [dict(version='2.0.0'),dict(instance=None),dict(open=False),dict(relayPID=71),dict(time=80),
                       dict(until=100),dict(checks={k:'ok' for k in keys[1:]}),dict(checks={}),dict(beat=False)]:
            self.assertIsNone(monitor.sample(sample(**kwargs),72,101,11))
            self.assertFalse(monitor.ready)
    def test_first_and_retry(self):
        monitor=P['RecoveryState']()
        self.assertIsNone(monitor.interrupted('guard',90,3))
        self.assertEqual(monitor.sample(sample(),72,100,5)['phase'],'first')
        self.assertEqual(monitor.interrupted('relay',101,6)['count'],1)
        self.assertIsNone(monitor.interrupted('relay',102,7))
        self.assertIsNone(monitor.sample(sample(),73,101,8))
        new=sample(relayPID=73,instance='2'*19)
        restored=monitor.sample(new,73,102,8.5)
        self.assertEqual((restored['count'],restored['elapsed'],restored['cause']),(1,2500,'relay'))
        self.assertNotIn('checks',restored)
        self.assertIsNone(monitor.sample(new,73,103,11))
        self.assertEqual(monitor.interrupted('recheck',103,12)['count'],1)
        self.assertEqual(monitor.sample(sample(),72,104,13)['cause'],'recheck')
        self.assertEqual(monitor.interrupted('private://host',105,14)['cause'],'link')
    def test_reason(self):
        cause=P['break_reason']
        for args,expected in [(('',1,False,False,False,False),'link'),(('',-9,False,False,False,False),'relay'),
            (('',-9,True,False,False,False),'guard'),(('',None,False,True,False,False),'timeout'),
            (('',-9,False,False,True,False),'recheck'),(('',-9,False,False,True,True),'wifi'),
            (('系统唤醒，重新全检',1,False,False,False,False),'wake')]:
            self.assertEqual(cause(*args),expected)
    def test_isolation_before_stop(self):
        tree=ast.parse((root/'mac/solo.py').read_bytes())
        tree.body=[n for n in tree.body if isinstance(n,ast.FunctionDef) and n.name=='isolate_child']
        ops=[]
        def guard(mode):
            ops.append(mode)
            if fail:raise OSError()
        env=dict(guard=guard,stopchild=lambda _:ops.append('stop'))
        exec(compile(tree,'solo.py','exec'),env)
        fail=False
        env['isolate_child'](Mock())
        self.assertEqual(ops,['isolate','stop','lock'])
        ops.clear();fail=True
        with self.assertRaises(OSError):env['isolate_child'](Mock())
        self.assertEqual(ops,['isolate','stop'])
    @unittest.skipUnless(sys.platform=='darwin','AppKit / JXA')
    def test_browser_coverage(self):
        js=(root/'mac/browser.js').read_text().replace('function run(args)','function fixture(args)')
        body=r"""
function run(){
 const safari={id:'com.apple.Safari',pid:101,label:'Safari',supported:true}
 const chrome={id:'com.google.Chrome',pid:21,label:'Chrome',supported:true}
 const unsupported={id:'test.unsupported',pid:11,label:'其他浏览器',supported:false}
 const secret='?sensitive=example'
 let closed=0,reads=0
 function check(ok){if(!ok)throw Error("fixture failed")}
 const tab={url:()=>{reads++;return 'https://claude.ai/'+secret},close:()=>{closed++}}
 const regular={tabs:()=>[tab]}
 const aux={tabs:()=>null,currentTab:()=>null,document:()=>null}
 const app=win=>({running:()=>true,windows:()=>win})
 const list=()=>[safari]
 const good=()=>app([regular,aux])
 const scope=perform('scope',list,good)
 check(reads===0 && closed===0 && scope.rows[0].state==='pending')
 const review=perform('review',list,good)
 check(review.remaining===1 && review.rows[0].matches===1 && !JSON.stringify(review).includes(secret) && closed===0)
 check(perform('close',()=>[safari,unsupported],good).unsupported===1 && closed===0)
 check(perform('close',()=>[safari,chrome],o=>o.pid===21?app([aux]):good()).held===1 && closed===0)
 check(perform('close',()=>[safari,safari],good).held===2 && !closed)
 check(perform('close',list,()=>app([regular,{tabs:()=>null,currentTab:()=>1,document:()=>null}])).held===1 && !closed)
 check(perform('close',list,()=>app([regular,{tabs:()=>{throw Error("permission")}}])).held===1 && !closed)
 let i=0
 check(perform('close',()=>++i===1?[safari]:[safari,chrome],good).held===1 && !closed)
 let seen=0
 const changing=()=>app([{tabs:()=>[{url:()=>++seen<3?'https://claude.ai/':'https://example.org/',close:()=>closed++}]}])
 check(perform('close',list,changing).held===1 && !closed)
 check(perform('close',list,good).closed===1 && closed===1)
 return "fixtures pass"
}
"""
        out=subprocess.check_output(['/usr/bin/osascript','-l','JavaScript','-'],input=(js+body).encode())
        self.assertEqual(out.strip(),b'fixtures pass')
if __name__=='__main__':unittest.main(verbosity=2)

