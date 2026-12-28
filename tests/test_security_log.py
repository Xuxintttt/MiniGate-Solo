"""Offline diagnostic tests, including malformed input and unwriteable storage."""
from pathlib import Path
import ast,json,runpy,unittest,time,contextlib
from unittest.mock import Mock
root=Path(__file__).resolve().parents[1]
p=runpy.run_path(str(root/'mac/policy.py'))
def data(**patch):
    return dict(dict(PID=723,Code='ssh_timeout',At=101,TCP=204,SSH=11002,RX=43,TX=860,First=310,Pinned=False),**patch)
def row(**options):
    return dict(dict(at=100,code='ssh_timeout',wifi='up',filter='blocked',tcp=204,ssh=11002,rx=43,tx=860,first=310,pin=False),**options)
def pick():
    tree=ast.parse((root/'mac/solo.py').read_bytes())
    tree.body=[node for node in tree.body if isinstance(node,ast.FunctionDef) and node.name in ['journal','trace_failure','dial_info']]
    env=dict(pol=dict(p,read_snapshot=lambda k,**a:data(At=int(time.time())) if k==1 else []),time=time,atomic=Mock(),
        call=lambda *a,**k:'status: active',mutex=lambda *a:contextlib.nullcontext(),JOURNAL=2,ATTEMPT=1)
    exec(compile(tree,'solo.py','exec'),env)
    return env
class Security(unittest.TestCase):
    def test_reason(self):
        mapping={'公网 NS 或 PTR 对照未通过，保持断网':'dns','DNS NS 对照返回 SERVFAIL':'dns',
            'DNS PTR 对照缺少本轮隧道证据':'dns','地区采样失败':'exit','地区采样 HTTP 状态异常 (503)':'exit',
            '地区采样正文传输中断，重试仍未完成':'exit','SSH 通道失去响应':'ssh_heartbeat','出口 SSH 已中断':'ssh_closed','WebRTC 探针未返回有效结果':'webrtc',
            'DNS 解析或异常请求检查失败':'dns','Mac 系统检查未通过 · 防火墙':'firewall','服务器规则变化':'server_policy',
            'SSH 身份验证被拒绝':'auth_denied','公钥改变，拒绝连接':'host_key','出口不一致':'exit',
            '24 小时已到，重新全检':'daily','随机输入 not-a-valid-host':'link'}
        for stage,cause in mapping.items():
            self.assertEqual(p['event_reason'](stage,'link',{}),cause)
        for why in ('guard','recheck','relay','wake'):
            self.assertEqual(p['event_reason']('SSH 通道失去响应',why,dict(reason='tcp_timeout')),why)
    def test_timestamp_and_pid(self):
        check=p['dial_measure']
        for patch in [dict(PID=722),dict(At=700),dict(At=0),dict(RX=-1),dict(Code='private'),dict(First='bad'),dict(Pinned='yes'),dict(TX=False)]:
            self.assertEqual(check(data(**patch),723,201),{})
        self.assertFalse(check(data(Code='connected'),723,102))
        self.assertEqual(check(data(Code='connected',Pinned=True),723,102,True)['pin'],True)
    def test_structured_only(self):
        output=p['dial_measure'](data(password='not-for-log',host='unique.test'),723,102)
        self.assertNotIn('not-for-log',str(output)); self.assertNotIn('unique.test',str(output))
        for item in [row(ip='unique.test'),row(code='not-for-log'),row(at=False),row(rx='unique.test'),row(filter='custom')]:
            with self.assertRaises(ValueError):p['event_document']([],item)
            self.assertNotIn('not-for-log',p['event_document']([item],row()).decode())
    def test_storage_bound(self):
        old=[row(at=100+i,code='direct_approved',retry=33,ms=9999999) for i in range(620)]
        out=p['event_document'](old,row(at=900))
        self.assertTrue(len(out)<=96*1024)
        items=json.loads(out)
        self.assertEqual(len(items),300)
        self.assertEqual(items[-1]['at'],900)
        old=items[:]
        self.assertEqual(len(json.loads(p['event_document']([row(code='wifi_down')],row(code='wifi_down')))),1)
        self.assertEqual(json.loads(p['event_document']('private',row())),[row()])
        self.assertEqual(items,old)
    def test_after_isolation(self):
        env=pick()
        env['trace_failure'](dict(Nic='en1'),'sensitive error','link',723,31,True)
        dest,payload=env['atomic'].call_args[0]
        self.assertEqual(dest,2)
        actual=json.loads(payload)[0]
        self.assertEqual((actual['filter'],actual['wifi'],actual['code'],actual['retry'],actual['rx']),('blocked','up','ssh_timeout',31,43))
        self.assertNotIn(b'sensitive',payload)
        env['trace_failure'](dict(Nic='en1'),'unknown','guard',723,1,False)
        self.assertEqual(json.loads(env['atomic'].call_args[0][1])[0]['filter'],'unknown')
    def test_broken_store_is_not_permission(self):
        env=pick()
        env['atomic'].side_effect=OSError('disk full')
        self.assertIsNone(env['journal']('requested','blocked'))
        env['pol']['read_snapshot']=Mock(side_effect=ValueError('corrupt'))
        self.assertIsNone(env['trace_failure']({},'','link',723,1,False))
    def test_display_mapping(self):
        source=(root/'mac/SafetyReview.swift').read_text(encoding='utf-8')
        for key in p['SECURITY_EVENTS']:self.assertIn('"'+key+'"',source)
        for kind in p['TRANSPORT_EVENTS']:self.assertIn('"'+kind.split('_')[1]+'"',source)
    def test_no_link_from_diagnostics_to_grant(self):
        src=(root/'mac/PanelActions.m').read_text(encoding='utf-8')
        code=src.split('static void securityHistory')[1].split('static void serve')[0]
        for unwanted in ('requestAction','posix_spawn','O_RDWR','O_WRONLY','execve','system('):self.assertNotIn(unwanted,code)
        self.assertIn('O_NOFOLLOW',code);self.assertIn('consoleOK(peer)',code)
        self.assertFalse(p['valid_heartbeat'](row(),100))
if __name__=='__main__':unittest.main(verbosity=2)
