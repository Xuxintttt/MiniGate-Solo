"""Offline exit tests with a simulated clock and process table. No passwords."""
import sys,os,unittest,runpy,signal,json,subprocess,tempfile
from pathlib import Path
R=Path(__file__).resolve().parents[1]
C=runpy.run_path(str(R/'mac/cleanup.py'))
Hold=C['Hold']
def table(rows):
    return '\n'.join(['1 0 0 101 5']+[' '.join(map(str,x)) for x in rows])
def view(rows,tracked=()):
    return C['family'](table(rows),set(tracked),501)
class Clock:
    def __init__(self):self.t=0
    def __call__(self):return self.t
    def delay(self,x):self.t+=x
class ExitTests(unittest.TestCase):
    def test_descendants(self):
        f=view([(4,3,501,220,0),(3,2,501,200,0),(2,1,501,190,1),(99,1,501,189,0)])
        self.assertEqual(set(f),{2,3,4})
    def test_orphan_reparent_and_pid_reuse(self):
        self.assertEqual(view([(90,1,501,6001,0)],[(90,6001)]),{90:(6001,0)})
        self.assertFalse(view([(90,1,501,6002,0)],[(90,6001)]))
    def test_protected_system_and_browsers(self):
        self.assertEqual(set(view([(20,1,501,901,1),(21,20,501,902,5),(22,21,501,903,0)])),{20})
        self.assertFalse(view([(22,1,501,1200,5)],[(22,1200)]))
    def test_uncertain_owner_or_unknown(self):
        for row in [(80,1,502,5000,2),(82,1,501,5000,4),(81,1,0,5000,3)]:
            with self.assertRaises(Hold):C['safe'](view([row]))
    def test_broken_inventory(self):
        with self.assertRaises(Hold):C['family']('',set(),501)
        with self.assertRaises(Hold):view([(2,1,501,90,1),(2,1,501,90,1)])
    def test_new_child_after_quiet_starts(self):
        clock=Clock(); sent=[];calls=[]
        def items(uid):return {77:(205,1)} if 1.1<=clock.t<=1.95 else {}
        c=C['clear'](501,clock,clock.delay,items,lambda uid,a:calls.append(clock.t),lambda u,a,s:sent.append(s),lambda *_:None)
        self.assertEqual((1,0),c)
        self.assertTrue(clock.t>3.5 and not sent and len(calls)==1)
    def test_signal_order(self):
        clock=Clock();events=[]
        def items(uid):return {77:(300,3)} if clock.t<11.35 else {}
        def send(uid,a,action):
            if a:events.append((action,clock.t))
        result=C['clear'](501,clock,clock.delay,items,lambda *_:None,send,lambda *_:None)
        self.assertEqual(result,(1,1))
        self.assertEqual([s for s,t in events],[signal.SIGTERM,signal.SIGKILL])
        self.assertGreaterEqual(events[0][1],7);self.assertGreaterEqual(events[1][1],11)
    def test_never_release_respawn(self):
        clock=Clock()
        with self.assertRaises(Hold):C['clear'](501,clock,clock.delay,lambda uid:{77:(int(clock.t*10)+1,3)},lambda *_:None,lambda *_:None,lambda *_:None)
    def test_browser_held(self):
        a=dict(browsers=1,held=0,unsupported=0,closed=0,remaining=0)
        self.assertTrue(C['browser_check'](a,False))
        for d in [dict(held=1),dict(unsupported=1),dict(remaining=1),dict(closed=1),dict(browsers='1'),dict(extra=1)]:
            with self.assertRaises(Hold):C['browser_check']({**a,**d},False)
    def test_network_and_jobs(self):
        for label in ['application.com.anthropic.claudefordesktop.42','com.anthropic.updater','local.claude-code']:
            self.assertTrue(C['running_jobs']('951 0 '+label))
        self.assertFalse(C['running_jobs']('999 0 com.apple.cloudd\n- 0 com.anthropic.job\n133 0 org.other.notclaude'))
        t='Local Address Foreign Address\ntcp4 0 0 198.19.77.2.42183 8.8.8.8.443 '
        self.assertTrue(C['active_sockets'](t+'ESTABLISHED',{'8.8.8.8'}))
        self.assertFalse(C['active_sockets'](t+'TIME_WAIT',{'8.8.8.8'}))
        self.assertFalse(C['active_sockets'](t+'ESTABLISHED',{'1.1.1.1'}))
        with self.assertRaises(Hold):C['active_sockets']('garbage',set())
    @unittest.skipUnless(sys.platform=='darwin','macOS JavaScript for Automation required')
    def test_tabs_isolated(self):
        # The mock owns all tabs. No automation events are sent to real apps.
        js=(R/'mac/browser.js').read_text()
        jxa='/usr/bin/osascript'
        raw=subprocess.check_output([jxa,'-l','JavaScript',R/'mac/browser.js','selftest'])
        self.assertEqual(raw.strip(),b'ok')
        js=js.replace('function run(args)','function runFixture(args)').replace('perform(args[0],discover,liveBrowser)','perform(args[0],mockRunning,mockBrowser)')
        tail='''
var names=["https://claude.ai/","https://icloud.com/","https://docs.claude.com/","https://other.test/claude.ai","https://fakeclaude.ai/"]
var tabs=names.map(function(s){return {url:function(){return s},close:function(){tabs.splice(tabs.indexOf(this),1)}}})
function mockRunning(){return [{id:"com.apple.Safari",label:"Safari",pid:4,supported:true}]}
function mockBrowser(id){return {running:function(){return true},windows:function(){return [{tabs:function(){return tabs.slice()}}]}}}
function run(args){
 const a=JSON.parse(runFixture(["close"])),b=JSON.parse(runFixture(["inspect"]));
 if (a.closed!==2 || b.remaining!==0 || tabs.length!==3 || a.held || b.held)throw Error("selective close");
 return "selective-ok"
}'''
        r=subprocess.run([jxa,'-l','JavaScript','-'],input=(js+tail).encode(),capture_output=True)
        self.assertEqual(r.stdout.strip(),b'selective-ok',r.stderr.decode())
if __name__=='__main__':unittest.main(verbosity=2)
